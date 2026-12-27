# frozen_string_literal: true

module Services
  module Books
    module Categorize
      # The origin and categories backfill. Picks the books still needing a judgment
      # for its scope (origin_only, categories_only, or all: either kind undone) and
      # plans a books.book_categorize run for each, SPACING seconds after
      # the one before (Wikimedia's pace of one request a second, with room for
      # the several requests a book's evidence takes).
      #
      # A book is done (per kind: books.origin, books.categories) when its latest row ran the current prompt
      # version, did not fail or skip, and did not defer its research (a deferred
      # book counts as done while categorize_backfill_research_daily_cap is 0, since
      # nothing could change its outcome, and in queue mode (research_via) whatever
      # the cap, since the backfill never researches there and the queue owns it). Books
      # with a running books.book_enrichment run are left out: that import's
      # categorize step judges them. Order: ranked books by rank, then books
      # with no real country or, for the categories scopes, no genre beyond
      # Fiction/Nonfiction, then the rest; ties
      # by id. Everything is one SQL relation, so no id list over the catalog
      # is built in Ruby.
      class Backfill
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        SPACING = 8
        BATCH = 500
        SCOPES = %w[origin_only categories_only all]
        DEFAULT_SCOPE = "origin_only"

        def self.call(scope:, limit:, label:, book_ids: nil)
          new(scope: scope, limit: limit, label: label, book_ids: book_ids).call
        end

        def self.refusal(scope)
          "unknown scope #{scope}; use one of #{SCOPES.join(", ")}" unless SCOPES.include?(scope)
        end

        def self.candidates(scope: DEFAULT_SCOPE, book_ids: nil)
          raise ArgumentError, refusal(scope) if refusal(scope)

          relation = ::Books::Book.where("NOT EXISTS (#{importing_runs.to_sql})")
          # origin_only and categories_only need one kind undone; all needs either.
          undone = kinds_for(scope).map { |kind, version| undone_sql(kind, version) }
          relation = relation.where(undone.join(" OR "))
          relation = relation.where(id: book_ids) if book_ids
          needs = []
          needs << no_real_country_sql if scope != "categories_only"
          needs << no_genre_sql if scope != "origin_only"
          relation.joins(ranked_join_sql).order(Arel.sql(
            "CASE WHEN ranked_items.rank IS NOT NULL THEN 0 WHEN #{needs.join(" OR ")} THEN 1 ELSE 2 END, " \
            "ranked_items.rank ASC NULLS LAST, books_books.id ASC"
          ))
        end

        def self.kinds_for(scope)
          origin = [Origin::Judge::KIND, Ai::Tasks::Books::BookOriginTask::PROMPT_VERSION]
          categories = [Categories::Judge::KIND, Ai::Tasks::Books::BookCategoriesTask::PROMPT_VERSION]
          case scope
          when "origin_only" then [origin]
          when "categories_only" then [categories]
          else [origin, categories]
          end
        end

        def self.no_real_country_sql
          ActiveRecord::Base.sanitize_sql_array([
            "NOT EXISTS (SELECT 1 FROM books_book_countries bc JOIN books_countries c ON c.id = bc.country_id " \
            "WHERE bc.book_id = books_books.id AND lower(c.name) NOT IN (?))",
            ::Services::Books::CountryLookup::PLACEHOLDERS
          ])
        end

        # No direct genre link besides Fiction/Nonfiction (inherited links do not count).
        def self.no_genre_sql
          ActiveRecord::Base.sanitize_sql_array([
            "NOT EXISTS (SELECT 1 FROM category_items ci JOIN categories cat ON cat.id = ci.category_id " \
            "WHERE ci.item_type = 'Books::Book' AND ci.item_id = books_books.id AND ci.source <> ? " \
            "AND cat.category_type = ? AND cat.deleted = FALSE AND cat.name NOT IN (?))",
            ::CategoryItem.sources[:inherited], ::Category.category_types[:genre], ::Books::Book::BOOK_TYPE_CATEGORY_NAMES
          ])
        end

        # Version 3 of the categories prompt (the label audit) is asked of ranked
        # books only: an unranked book judged under version 2 stays done, or every
        # weekly run would judge the whole catalog again.
        UNRANKED_CATEGORIES_VERSION = 2

        # For a relation that has ranked_items joined.
        def self.undone_sql(kind, version)
          sql = "NOT EXISTS (#{done_rows(kind, version).to_sql})"
          return sql unless kind == Categories::Judge::KIND

          "(#{sql} AND (ranked_items.rank IS NOT NULL OR NOT EXISTS (#{done_rows(kind, UNRANKED_CATEGORIES_VERSION).to_sql})))"
        end

        def self.candidates_undone(ids, kind, version)
          ::Books::Book.where(id: ids).joins(ranked_join_sql).where(undone_sql(kind, version)).pluck(:id)
        end

        def self.ranked_join_sql
          ActiveRecord::Base.sanitize_sql_array([
            "LEFT JOIN ranked_items ON ranked_items.item_type = 'Books::Book' " \
            "AND ranked_items.item_id = books_books.id AND ranked_items.ranking_configuration_id = ?",
            ::Books::RankingConfiguration.default_primary&.id
          ])
        end

        # Correlated on books_books.id (NOT EXISTS anti-joins, not NOT IN).
        def self.done_rows(kind, version)
          # A newer agent row that applied nothing is invisible here: it must neither count as
          # done nor displace the paid pipeline's judgment as the latest row.
          newer_agent_unapplied = ActiveRecord::Base.sanitize_sql_array([
            "newer.mode = ? AND newer.outcome IS DISTINCT FROM ?", Enrichment.modes[:agent], Enrichment.outcomes[:applied]
          ])
          rows = Enrichment.where(enrichable_type: "Books::Book", kind: kind)
            .where("enrichments.enrichable_id = books_books.id")
            .where("NOT EXISTS (SELECT 1 FROM enrichments newer WHERE newer.enrichable_type = enrichments.enrichable_type " \
              "AND newer.enrichable_id = enrichments.enrichable_id AND newer.kind = enrichments.kind AND newer.id > enrichments.id " \
              "AND NOT (#{newer_agent_unapplied}))")
            .where("enrichments.facts->>'prompt_version' = ?", version.to_s)
            .where.not(outcome: [:failed, :skipped])
            # An agent answered from its own web search, without the evidence the backfill
            # gathers. Only an agent row that applied is done; one that applied nothing
            # leaves the book for the backfill to try.
            .where("enrichments.mode <> ? OR enrichments.outcome = ?", Enrichment.modes[:agent], Enrichment.outcomes[:applied])
            .select("1")
          # A deferred book waits for research, which the cap at 0 never grants.
          # Read at call time so raising the cap makes them candidates again. In queue
          # mode the research is the queue's, so a deferred row is done whatever the cap.
          if Rails.application.config.x.ai.categorize_backfill_research_daily_cap.to_i > 0 &&
              !Services::EnrichmentQueue::ResearchRoute.queue?
            rows = rows.where("enrichments.facts->>'deferred_research' IS DISTINCT FROM 'true'")
          end
          rows
        end

        def self.importing_runs
          ::WorkflowRun.running.where(workflow: ::Workflows::Books::BookEnrichment.workflow, enrichable_type: "Books::Book")
            .where("workflow_runs.enrichable_id = books_books.id").select("1")
        end

        def initialize(scope:, limit:, label:, book_ids:)
          @scope = scope
          @limit = limit
          @label = label
          @book_ids = book_ids
        end

        def call
          refusal = self.class.refusal(@scope)
          return Result.new(success?: false, data: nil, errors: [refusal]) if refusal

          relation = self.class.candidates(scope: @scope, book_ids: @book_ids)
          relation = relation.limit(@limit) if @limit
          planned = 0
          reused = 0
          fresh = 0
          first_slot = first_slot_time
          relation.pluck(:id).each_slice(BATCH) do |ids|
            books = ::Books::Book.where(id: ids).index_by(&:id)
            running = running_book_ids(ids)
            run_scopes = run_scopes_for(ids)
            ids.each do |id|
              # Merged or deleted since the pluck: not planned, not counted.
              next unless (book = books[id])

              # A reused run keeps its old slot (the Planner ignores start_after for
              # it), so only books that get a new run advance the slot counter.
              reuse = running.include?(id)
              ActiveRecord::Base.transaction do
                ::Workflows::Books::BookCategorize.start(
                  book, initiated_by: "backfill",
                  options: {"context" => "backfill", "label" => @label, "scope" => run_scopes.fetch(id, @scope)},
                  start_after: first_slot + (fresh * SPACING).seconds
                )
              end
              reused += 1 if reuse
              fresh += 1 unless reuse
              planned += 1
            end
          end

          Result.new(success?: true, errors: [], data: {planned: planned, reused: reused, done_at: first_slot + (fresh * SPACING).seconds})
        end

        private

        # A planning job re-run mid-plan would otherwise lay its slots over the
        # earlier run's: start after the latest evidence step still waiting.
        def first_slot_time
          now = Time.current
          latest = ::WorkflowStep.joins(:run)
            .merge(::WorkflowRun.running.where(workflow: ::Workflows::Books::BookCategorize.workflow))
            .where(key: "evidence").maximum(:run_after)
          return now unless latest && latest > now

          latest + SPACING.seconds
        end

        # Under "all", a book already done for one kind must not be judged for it
        # again (a second AI call): its run is narrowed to the other kind.
        def run_scopes_for(ids)
          return {} unless @scope == "all"

          origin, categories = self.class.kinds_for("all").map do |kind, version|
            # The complement of the candidates' own rule, so both read "done" the same way.
            ids.to_set - self.class.candidates_undone(ids, kind, version)
          end
          ids.each_with_object({}) do |id, scopes|
            scopes[id] = "categories_only" if origin.include?(id)
            scopes[id] = "origin_only" if categories.include?(id)
          end
        end

        def running_book_ids(ids)
          ::WorkflowRun.running.where(workflow: ::Workflows::Books::BookCategorize.workflow, enrichable_type: "Books::Book", enrichable_id: ids)
            .pluck(:enrichable_id).to_set
        end
      end
    end
  end
end
