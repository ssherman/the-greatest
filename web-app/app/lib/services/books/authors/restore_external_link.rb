# frozen_string_literal: true

module Services
  module Books
    module Authors
      # Undoes RejectExternalLink for one decision (spec 2026-12-21): a person
      # rejected a Wikidata or VIAF record by mistake. Restoring confirms this
      # decision and every other decision of its finder that shares one of its
      # banned ids (its key, and for Wikidata the `redirected_from` ids on its
      # own ledger rows), which lifts the ban on those ids, and puts the
      # record's own identifier back on the author as an admin write. It
      # leaves the other finder's decisions rejected, and does not restore the
      # facts the reject reverted; the re-run it plans re-derives them.
      # Refused, changing nothing, when the author already holds an id of that
      # type (one Wikidata id and one VIAF id per author) or another author
      # holds this one.
      class RestoreExternalLink
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        def self.call(decision:, user:)
          new(decision: decision, user: user).call
        end

        def initialize(decision:, user:)
          @decision = decision
          @user = user
          @author = decision.subject
        end

        def call
          code, message = refusal
          return refused(message, code) if code

          restored = nil
          identifier = nil
          failure = nil
          ::ActiveRecord::Base.transaction do
            decision.lock!
            @author = decision.subject
            # The author too, as Identifiers::AdminWrite#add does, so a
            # concurrent admin add cannot leave two ids of one type.
            author.lock! if author.is_a?(::Books::Author)
            # Checked again under the lock: a concurrent restore may have
            # won, and two ids of one type must never be held.
            failure = refusal
            next if failure.first

            restored = targets.each { |target| mark_restored(target) }
            identifier = author.identifiers.create!(identifier_type: identifier_type, value: key, source: :admin)
            # Planned inside the transaction, last, so a restore never commits
            # without its re-run (the same reason as RejectExternalLink).
            ::Workflows::Books::AuthorEnrichment.start(author, initiated_by: "restore_external_link",
              options: rerun_options, start_after: RejectExternalLink::RERUN_DELAY.seconds.from_now, supersede: true)
          end
          return refused(failure.last, failure.first) if failure&.first

          Result.new(success?: true, data: {decisions: restored, identifier: identifier}, errors: [])
        end

        private

        attr_reader :decision, :user, :author

        def source = RejectedRecords::FINDERS[decision.finder]

        def key = decision.selected_candidate&.dig("external_key").presence

        def source_label = {"wikidata" => "Wikidata", "viaf" => "VIAF"}.fetch(source)

        def identifier_type = RejectExternalLink::OWN_IDENTIFIER.fetch(source)

        # [code, message], or [nil, nil] when the restore may go ahead.
        def refusal
          return [:invalid, "Only a Wikidata or VIAF link decision can be restored."] unless source
          return [:invalid, "Only a decision that matched a record can be restored."] unless decision.matched? && key
          return [:conflict, "This link is not rejected."] unless decision.verdict_rejected?
          return [:invalid, "The author is gone."] unless author.is_a?(::Books::Author)

          held = author.identifiers.find_by(identifier_type: identifier_type)
          return [:invalid, "The author holds #{source_label} #{held.value}: remove it first."] if held

          owner = ::Identifier.where(identifier_type: identifier_type, value: key, identifiable_type: "Books::Author")
            .where.not(identifiable_id: author.id).first
          return [:invalid, "#{key} belongs to author #{owner.identifiable_id}."] if owner

          [nil, nil]
        end

        # A VIAF restore starts the run at the VIAF step: AuthorEnrichment skips
        # VIAF whenever the Wikidata step matches, so a run from the top would
        # never re-derive the VIAF facts the reject reverted.
        def rerun_options = (source == "viaf") ? {refresh: true, start_at: "viaf"} : {refresh: true}

        def refused(message, code) = Result.new(success?: false, data: {code: code}, errors: [message])

        # This decision first, then the closure over the author's rejected
        # decisions of the same finder: any whose banned ids meet the set
        # gathered so far joins it and adds its own ids, until nothing new
        # joins. The reject sweeps at least this wide, so every id it banned
        # for the item is lifted.
        def targets
          pool = ::MatchDecision.verdict_rejected.where(subject: author, finder: decision.finder, outcome: :matched)
            .order(:created_at, :id).to_a - [decision]
          redirects = redirects_by_decision([decision] + pool)
          ids = banned_ids(decision, redirects).to_set
          joined = []
          loop do
            found = (pool - joined).select { |target| banned_ids(target, redirects).any? { |id| ids.include?(id) } }
            break if found.empty?

            joined.concat(found)
            found.each { |target| ids.merge(banned_ids(target, redirects)) }
          end
          [decision] + joined
        end

        def banned_ids(target, redirects)
          ([target.selected_candidate&.dig("external_key")] + redirects.fetch(target.id, [])).compact.map(&:to_s)
        end

        # {decision_id => ["Q9", ...]}; only Wikidata ledger rows carry redirects.
        def redirects_by_decision(list)
          return {} unless source == "wikidata"

          ::Enrichment.where(match_decision_id: list.map(&:id))
            .each_with_object(Hash.new { |hash, id| hash[id] = [] }) do |row, map|
              fact = row.facts["wikidata_qid"]
              map[row.match_decision_id].concat(Array(fact["redirected_from"])) if fact.is_a?(Hash)
            end
        end

        def mark_restored(target)
          target.update!(verdict: :confirmed)
          note = "Link restored."
          note += " Earlier note: #{target.review_note}" if target.review_note.present?
          target.review!(by: user, note: note)
        end
      end
    end
  end
end
