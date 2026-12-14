# frozen_string_literal: true

module Services
  # Finds person accounts that share one sign-in uid but carry different
  # emails, and removes the uid from the ones it does not belong to.
  #
  # Some rows were copied in carrying a uid that belongs to another person's
  # account. Which row owns the uid is decided by Firebase, not by us: the
  # owner is the one row whose email appears on a TRUSTED provider record of
  # that Firebase account (the same provider list sign-in trusts; a password
  # record's address is unverified and counts for nothing). Anything we cannot prove (blank email, failed lookup,
  # zero or several matches) is reported and left alone.
  #
  # Dry run by default; pass apply: true to write.
  class SharedAuthUidCleanup
    Result = Struct.new(:success?, :data, :errors, keyword_init: true)

    def self.call(apply: false, project_id: Rails.application.config.x.firebase_project_id, &block)
      new(apply: apply, project_id: project_id).call(&block)
    end

    def initialize(apply:, project_id:)
      @apply = apply
      @project_id = project_id
    end

    # Yields each group as soon as it is decided (and applied), so a caller can
    # report progress that survives a later crash.
    def call
      same_person = 0
      groups = []

      shared_uids.each do |uid|
        rows = User.person.where(auth_uid: uid).order(:id).to_a
        if rows.map { |u| u.email.to_s.strip.downcase }.reject(&:blank?).uniq.size < 2 && rows.none? { |u| u.email.blank? }
          same_person += 1
          next
        end
        group = process(uid, rows)
        groups << group
        yield group if block_given?
      end

      Result.new(success?: true, errors: [], data: {applied: @apply, same_person_groups: same_person, groups: groups})
    end

    private

    def shared_uids
      User.person.where.not(auth_uid: [nil, ""]).group(:auth_uid).having("count(*) > 1").pluck(:auth_uid)
    end

    def process(uid, rows)
      group = {uid_prefix: uid.first(6), row_ids: rows.map(&:id), kept_id: nil, cleared_ids: [], decision: :inconclusive, reason: nil,
               revoked_tokens: 0, revoked_connections: 0}
      return group.merge(reason: "blank email") if rows.any? { |u| u.email.blank? }

      entries = begin
        FirebaseAccountLookup.call(uid, project_id: @project_id)
      rescue FirebaseAccountLookup::Error, GoogleServiceAccountToken::Error
        return group.merge(reason: "lookup failed")
      end

      trusted = AuthenticationService::TRUSTED_EMAIL_PROVIDERS
      owner_emails = entries.filter_map { |e| e["email"]&.downcase.presence if trusted.include?(e["providerId"]) }
      owners = rows.select { |u| owner_emails.include?(u.email.downcase) }
      return group.merge(reason: "no owner match") if owners.empty?
      return group.merge(reason: "several owner matches") if owners.size > 1

      kept = owners.first
      stray = rows - [kept]
      counts = @apply ? clear(stray, entries) : would_revoke(stray)
      group.merge(decision: :fix, kept_id: kept.id, cleared_ids: stray.map(&:id)).merge(counts)
    end

    # Dry-run counterpart of clear: what an apply would revoke, without writing.
    def would_revoke(rows)
      {revoked_tokens: rows.sum { |u| u.api_tokens.count },
       revoked_connections: rows.sum { |u| u.oauth_connections.live.count }}
    end

    def clear(rows, entries)
      raw_ids = entries.filter_map { |e| e["rawId"] }
      names = entries.filter_map { |e| e["displayName"] }
      photos = entries.filter_map { |e| e["photoUrl"] }

      tokens = 0
      connections = 0
      User.transaction do
        rows.each do |user|
          user.sessions.destroy_all
          tokens += user.api_tokens.destroy_all.size
          user.oauth_connections.live.each do |connection|
            Oauth::Connections.revoke!(connection)
            connections += 1
          end
          attrs = {auth_uid: nil, provider_data: {}, auth_data: nil, updated_at: Time.current}
          attrs[:external_provider_uid] = nil if raw_ids.include?(user.external_provider_uid)
          attrs[:display_name] = nil if names.include?(user.display_name)
          attrs[:photo_url] = nil if photos.include?(user.photo_url)
          user.update_columns(attrs)
        end
      end
      {revoked_tokens: tokens, revoked_connections: connections}
    end
  end
end
