# frozen_string_literal: true

module Services
  module Books
    module Authors
      # One-time cleanup of the Wikidata and VIAF review queue for decisions
      # recorded under the old flag rule, which flagged every unsure "no match".
      # Safe to repeat: a second run finds nothing left to unflag, and an author
      # whose re-run is still going is counted as already running, never started
      # again.
      #
      # It unflags pending unmatched decisions that were not a fallback (nothing
      # was written, so there is nothing to confirm), and pending fallbacks that a
      # newer decision of the same finder and author has replaced. It never touches
      # a matched decision or a reviewed one, and clearing sets only needs_review
      # false: it is not a review.
      #
      # A fallback is a failed AI call, so its author is re-run: a run that starts
      # at the Wikidata step, or at the VIAF step when only VIAF's latest decision
      # was a fallback. Wikidata starts are spaced SPACING seconds apart (the
      # Wikimedia pace, shared with books:authors:enrich); the VIAF line paces
      # itself. The counts are the same in a dry run and an apply.
      class ClearDecisionQueue
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        FINDERS = [ResolveWikidata.name, ResolveViaf.name].freeze
        INITIATED_BY = "decision_queue_clear"
        SPACING = Backfill::SPACING

        def self.call(apply: false) = new(apply: apply).call

        def initialize(apply:)
          @apply = apply
        end

        def call
          no_match = no_match_scope
          superseded = ::Services::MatchDecisions::Supersede.stale(FINDERS).where(decided_by: :fallback)
          wikidata, viaf, already_running = rerun_author_ids
          data = {no_match: no_match.count, superseded: superseded.count, rerun_wikidata: wikidata.size,
                  rerun_viaf: viaf.size, already_running: already_running}

          if @apply
            now = Time.current
            no_match.update_all(needs_review: false, updated_at: now)
            superseded.update_all(needs_review: false, updated_at: now)
            start_runs(wikidata, viaf)
          end
          Result.new(success?: true, errors: [], data: data)
        end

        private

        def no_match_scope
          ::MatchDecision.needing_review
            .where(finder: FINDERS, outcome: :unmatched)
            .where.not(decided_by: :fallback)
        end

        # [wikidata author ids, viaf author ids, how many were left out as already running]
        def rerun_author_ids
          wikidata = latest_fallback_author_ids(ResolveWikidata.name)
          viaf = latest_fallback_author_ids(ResolveViaf.name)
          running = active_run_author_ids & (wikidata | viaf)
          wikidata -= running
          viaf -= running
          [wikidata, viaf - wikidata, running.size]
        end

        # Pending fallbacks that are their author's latest decision of the finder.
        # A deleted author or a placeholder drops out at the join with the author.
        def latest_fallback_author_ids(finder)
          subjects = ::MatchDecision.needing_review
            .where(finder: finder, decided_by: :fallback, subject_type: "Books::Author")
            .where(
              "NOT EXISTS (SELECT 1 FROM match_decisions newer " \
              "WHERE newer.finder = match_decisions.finder " \
              "AND newer.subject_type = match_decisions.subject_type " \
              "AND newer.subject_id = match_decisions.subject_id " \
              "AND newer.id > match_decisions.id)"
            ).select(:subject_id)
          ::Books::Author.where(id: subjects, exclude_from_rankings: false).order(:id).pluck(:id)
        end

        def active_run_author_ids
          ::WorkflowRun.running.where(workflow: ::Workflows::Books::AuthorEnrichment.workflow).pluck(:enrichable_id)
        end

        def start_runs(wikidata, viaf)
          authors = ::Books::Author.where(id: wikidata + viaf).index_by(&:id)
          options = {refresh: true, allow_research: false, skip_ai_if_ran: true}
          wikidata.each_with_index do |id, index|
            ::Workflows::Books::AuthorEnrichment.start(authors.fetch(id), initiated_by: INITIATED_BY,
              options: options, start_after: (index * SPACING).seconds.from_now)
          end
          viaf.each do |id|
            ::Workflows::Books::AuthorEnrichment.start(authors.fetch(id), initiated_by: INITIATED_BY,
              options: options.merge(start_at: "viaf"))
          end
        end
      end
    end
  end
end
