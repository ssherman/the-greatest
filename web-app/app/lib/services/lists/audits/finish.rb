module Services
  module Lists
    module Audits
      class Finish
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        # Our own sites, which show our data back to an agent and often top a
        # search for a list. The apexes cover the legacy sites and every
        # subdomain (new., dev., www.), so this does not follow DOMAIN config.
        OWN_SITE_ROOTS = %w[thegreatestbooks.org thegreatestmusic.org thegreatest.games].freeze
        ARCHIVE_HOSTS = %w[web.archive.org archive.org archive.ph archive.today].freeze

        # rows_match_source: true clears the list's items_need_revision flag. It is the
        # only way an agent clears it (AdminUpdate refuses false), so it is tied to a
        # verified finish with no book request still in flight for the list.
        #
        # A list claimed from the unapproved-lists queue is finished with the lease
        # token, and a verified finish with every row in place activates it on one
        # global books ranking (ranking_configuration_id, else the primary one).
        def self.call(audit:, user:, verdict:, note:, sources:, rows_match_source: false, lease_token: nil, ranking_configuration_id: nil)
          new(audit: audit, user: user, verdict: verdict, note: note, sources: sources, rows_match_source: rows_match_source,
            lease_token: lease_token, ranking_configuration_id: ranking_configuration_id).call
        end

        def initialize(audit:, user:, verdict:, note:, sources:, rows_match_source: false, lease_token: nil, ranking_configuration_id: nil)
          @lease_token = lease_token
          @ranking_configuration_id = ranking_configuration_id
          @audit = audit
          @user = user
          @verdict = verdict.to_s
          @note = note
          @sources = sources
          @rows_match_source = rows_match_source == true
        end

        # Lock order everywhere: the list row, then its audit row.
        def call
          @audit.list.with_lock do
            @audit.with_lock do
              unless @audit.in_progress? && @audit.user_id == @user.id
                next failure(["Audit #{@audit.id} is not yours to finish"], conflict: true)
              end

              @intake = ::Services::Lists::Intake::Queue.held?(@audit.list)
              if @intake
                if (failed = ::Services::WorkQueue::Lease.lease_failure(@audit.list, @lease_token, "api"))
                  next failure([failed.errors.first[:detail]], conflict: true)
                end
              elsif @ranking_configuration_id
                next failure(["ranking_configuration_id is only for a list claimed from the unapproved-lists queue"])
              end

              problems = validation_errors
              next failure(problems) if problems.any?

              refusal = resolve_ranking
              next failure([refusal]) if refusal

              pending = pending_submissions
              if @rows_match_source
                next failure(["rows_match_source needs a verified verdict"]) unless @verdict == "verified"
                if pending.any?
                  next failure(["rows_match_source cannot be used while book requests for this list are pending: #{pending.join(", ")}"])
                end
              end

              activated = activate?(pending)
              if @intake && activated && !@ranking
                @ranking = ::Books::RankingConfiguration.default_primary
                refusal = @ranking ? ::Services::Lists::AdminCreate.refusal_for(@ranking, @ranking.id) : "there is no main books ranking; pass ranking_configuration_id"
                next failure([refusal]) if refusal
              end

              @audit.list.update!(items_need_revision: false) if @rows_match_source && @audit.list.items_need_revision
              @audit.list.update!(status: :active, activate_after_audit: false) if activated
              ::RankedList.find_or_create_by!(list: @audit.list, ranking_configuration: @year_ranking) if activated && @year_ranking && !@intake
              request_year_refresh if activated && @year_ranking
              if @intake
                ::RankedList.find_or_create_by!(list: @audit.list, ranking_configuration: @ranking) if activated
                @audit.list.update!(::Services::WorkQueue::Lease.released.merge(activated ? {} : {needs_human_at: Time.current}))
              end

              after = Snapshot.call(@audit.list)
              @audit.update!(
                verdict: @verdict, note: @note, sources: @sources, after: after,
                field_changes: Diff.call(before: @audit.before, after: after).merge("pending_submissions" => pending),
                status: :finished, finished_at: Time.current, lease_expires_at: nil
              )
              Result.new(success?: true, data: {audit: @audit, activated: activated, ranking_configuration_id: (@ranking.id if activated && @ranking)}, errors: [])
            end
          end
        end

        private

        # A list with covered_year goes on that year's ranking and nowhere else,
        # so an explicit ranking id must agree with it. A list without one may
        # not be put on a year ranking by id: set covered_year instead.
        # Returns a refusal message, or nil with @ranking (and @year_ranking) set.
        def resolve_ranking
          list = @audit.list
          if list.covered_year.present?
            @year_ranking = @ranking = ::Books::RankingConfiguration.year_ranking_for(list.covered_year)
            return "No year ranking for #{list.covered_year}" unless @ranking
            if @ranking_configuration_id && @ranking_configuration_id.to_s != @ranking.id.to_s
              return "ranking_configuration_id #{@ranking_configuration_id} disagrees with covered_year #{list.covered_year}: this list belongs on the #{@ranking.name} ranking (id #{@ranking.id}); omit ranking_configuration_id"
            end
          elsif @intake && @ranking_configuration_id
            @ranking = ::Books::RankingConfiguration.find_by(id: @ranking_configuration_id)
            refusal = ::Services::Lists::AdminCreate.refusal_for(@ranking, @ranking_configuration_id)
            return refusal if refusal
            if @ranking.year_ranking?
              @ranking = nil
              return "ranking_configuration_id #{@ranking_configuration_id} is a year ranking: set covered_year on the list instead"
            end
          end
          nil
        end

        # Activation changes the year ranking's list set, so it is rebuilt once
        # the outermost transaction commits.
        def request_year_refresh
          year_ranking = @year_ranking
          ActiveRecord.after_all_transactions_commit do
            ::Services::RankingConfigurations::RequestRefresh.call(config: year_ranking)
          end
        end

        # A list create_admin_list made goes live only on a finish that says the
        # research held up: verified, every row in place, no requested book still
        # on its way. The list row is locked (and re-read) first, so a status changed
        # by hand mid-audit wins and cannot slip in before the update.
        def activate?(pending)
          list = @audit.list
          list.lock!
          @verdict == "verified" && (list.activate_after_audit || @intake) && list.unapproved? &&
            (@rows_match_source || !list.items_need_revision) && pending.empty?
        end

        # Admin requests for new books on this list that are still queued or being
        # looked up; the audit is not the whole story while they are. A request
        # that ended needs_details has nobody to move it on, so it is not pending.
        def pending_submissions
          ::Books::BookSubmission.origin_admin.where(status: ::Books::BookSubmission::IN_PROGRESS_STATUSES).where(list_id: @audit.list_id).order(:id).pluck(:id)
        end

        def validation_errors
          errors = []
          errors << "verdict must be verified or unverifiable" unless ::ListAudit.verdicts.key?(@verdict)
          errors << "note is required" if @note.to_s.strip.empty?
          if !@sources.is_a?(Array) || !@sources.all? { |s| http_url?(s) }
            errors << "sources must be an array of http(s) URLs"
          elsif @sources.empty? && @verdict == "verified"
            errors << "a verified audit needs at least one source"
          elsif (own = @sources.select { |s| own_site?(s) }).any?
            errors << "sources must not be our own site or a copy of it: #{own.join(", ")}"
          end
          errors
        end

        # A host on one of our domains, or an archive copy whose path is a URL
        # on one of them (web.archive.org/web/<stamp>/https://thegreatestbooks.org/...).
        def own_site?(value)
          uri = URI.parse(value)
          host = uri.host.to_s.downcase
          return true if own_host?(host)
          return false unless ARCHIVE_HOSTS.any? { |archive| host == archive || host.end_with?(".#{archive}") }

          archived = uri.path.to_s[%r{(?:https?:/{1,2})?([^/]+\.[a-z]+)/?}i, 1]
          archived.present? && own_host?(archived.downcase.delete_prefix("www."))
        rescue URI::InvalidURIError
          false
        end

        def own_host?(host)
          OWN_SITE_ROOTS.any? { |root| host == root || host.end_with?(".#{root}") }
        end

        def http_url?(value)
          return false unless value.is_a?(String)
          uri = URI.parse(value)
          uri.is_a?(URI::HTTP) && uri.host.present?
        rescue URI::InvalidURIError
          false
        end

        def failure(errors, conflict: false)
          Result.new(success?: false, data: conflict ? {conflict: true} : {}, errors: errors)
        end
      end
    end
  end
end
