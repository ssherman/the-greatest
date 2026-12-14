# frozen_string_literal: true

module Services
  # Finds person accounts that share one sign-in uid but carry different
  # emails, and removes the uid from the ones it does not belong to.
  #
  # Some rows were copied in carrying a uid that belongs to another person's
  # account. Which row owns the uid is decided by Firebase, not by us: the
  # owner is the one row whose email appears on a provider record of that
  # Firebase account. Anything we cannot prove (blank email, failed lookup,
  # zero or several matches) is reported and left alone.
  #
  # Dry run by default; pass apply: true to write.
  class SharedAuthUidCleanup
    Result = Struct.new(:success?, :data, :errors, keyword_init: true)

    def self.call(apply: false, project_id: Rails.application.config.x.firebase_project_id)
      new(apply: apply, project_id: project_id).call
    end

    def initialize(apply:, project_id:)
      @apply = apply
      @project_id = project_id
    end

    def call
      same_person = 0
      groups = []

      shared_uids.each do |uid|
        rows = User.person.where(auth_uid: uid).order(:id).to_a
        if rows.map { |u| u.email.to_s.strip.downcase }.reject(&:blank?).uniq.size < 2 && rows.none? { |u| u.email.blank? }
          same_person += 1
          next
        end
        groups << process(uid, rows)
      end

      Result.new(success?: true, errors: [], data: {applied: @apply, same_person_groups: same_person, groups: groups})
    end

    private

    def shared_uids
      User.person.where.not(auth_uid: [nil, ""]).group(:auth_uid).having("count(*) > 1").pluck(:auth_uid)
    end

    def process(uid, rows)
      group = {uid_prefix: uid.first(8), row_ids: rows.map(&:id), kept_id: nil, cleared_ids: [], decision: :inconclusive, reason: nil}
      return group.merge(reason: "blank email") if rows.any? { |u| u.email.blank? }

      entries = begin
        FirebaseAccountLookup.call(uid, project_id: @project_id)
      rescue FirebaseAccountLookup::Error
        return group.merge(reason: "lookup failed")
      end

      owner_emails = entries.filter_map { |e| e["email"]&.downcase.presence }
      owners = rows.select { |u| owner_emails.include?(u.email.downcase) }
      return group.merge(reason: "no owner match") if owners.empty?
      return group.merge(reason: "several owner matches") if owners.size > 1

      kept = owners.first
      stray = rows - [kept]
      clear(stray, entries) if @apply
      group.merge(decision: :fix, kept_id: kept.id, cleared_ids: stray.map(&:id))
    end

    def clear(rows, entries)
      raw_ids = entries.filter_map { |e| e["rawId"] }
      names = entries.filter_map { |e| e["displayName"] }
      photos = entries.filter_map { |e| e["photoUrl"] }

      User.transaction do
        rows.each do |user|
          user.sessions.destroy_all
          attrs = {auth_uid: nil, provider_data: {}, auth_data: nil, updated_at: Time.current}
          attrs[:external_provider_uid] = nil if raw_ids.include?(user.external_provider_uid)
          attrs[:display_name] = nil if names.include?(user.display_name)
          attrs[:photo_url] = nil if photos.include?(user.photo_url)
          user.update_columns(attrs)
        end
      end
    end
  end
end
