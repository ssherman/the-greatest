# frozen_string_literal: true

module Services
  module Books
    class UndoMerge
      # The work an undo leaves for after its commit, as the merger leaves its own:
      # reindexing, inherited categories, review summaries, counter caches, buy links,
      # rankings and the favorites list. The undo has committed by the time this runs,
      # so each step is attempted on its own and a failure is logged, never raised.
      class FollowUps
        REINDEX_BATCH_SIZE = 1000

        def self.call(snapshot:) = new(snapshot).call

        def initialize(snapshot)
          @snapshot = snapshot
          @ids = [snapshot.source_id, snapshot.target_id]
        end

        def call
          step(:reindex) { reindex }
          step(:category_counters) { reset_counters(::Category, "category_items", "category_id", :category_items) }
          step(:ranking_refresh) do
            ::Services::RankingConfigurations::RequestRefresh.call_for_ids(@snapshot.affected_ranking_configuration_ids, delay: 5.minutes)
          end
          if @snapshot.item_type == "Books::Book"
            book_steps
          else
            author_steps
          end
        end

        private

        def book_steps
          step(:ancestor_reconciler) { ::Categories::AncestorReconciler.call(item_ids: @ids) }
          step(:review_summaries) { @ids.each { |id| ::Services::Reviews::SummaryRecalculator.recalculate("Books::Book", id) } }
          step(:country_counters) { reset_counters(::Books::Country, "books_book_countries", "country_id", :book_countries) }
          step(:buy_links) { ::Books::Book.where(id: @ids).find_each { |book| sync_buy_links(book) } }
          step(:favorites_list) { GenerateUserFavoritesListsJob.perform_async("Books::UserList") }
        end

        # Books embed their authors' names, so every book the source was credited on is
        # reindexed too (the survivor's own bibliography is not: its credits did not move).
        # Two steps books have are absent on purpose: Categories::AncestorReconciler
        # works on Books::Book ids only (authors have no inherited links), and there
        # is no author counter on a country.
        def author_steps
          step(:reindex_books) { request_index("Books::Book", credited_book_ids) }
        end

        def credited_book_ids
          [@snapshot.before, @snapshot.after].flat_map do |side|
            Array(side["books_book_authors"]).select { |row| row["author_id"] == @snapshot.source_id }.map { |row| row["book_id"] }
          end.compact.uniq
        end

        def reindex
          request_index(@snapshot.item_type, @ids)
        end

        def request_index(parent_type, ids)
          return if Services::BooksMigration.search_indexing_suppressed?

          now = Time.current
          ids.each_slice(REINDEX_BATCH_SIZE) do |batch|
            SearchIndexRequest.insert_all(batch.map do |id|
              {parent_type: parent_type, parent_id: id, action: SearchIndexRequest.actions[:index_item], created_at: now, updated_at: now}
            end)
          end
        end

        # Every parent a captured row named, before or after the merge: the undo moved
        # those rows with raw SQL, which no counter cache sees.
        def reset_counters(model, table, column, association)
          parent_ids = [@snapshot.before, @snapshot.after].flat_map { |side| Array(side[table]).map { |row| row[column] } }
          model.where(id: parent_ids.compact.uniq).pluck(:id).each { |id| model.reset_counters(id, association) }
        end

        def sync_buy_links(book)
          result = ::Services::Books::BuyLinks::Sync.call(book: book)
          log(:buy_links, result.errors.join(", ")) unless result.success?
        end

        def step(name)
          yield
        rescue => error
          log(name, "#{error.class}: #{error.message}")
        end

        def log(name, message)
          Rails.logger.error(
            "Services::Books::UndoMerge: undo of #{@snapshot.item_type} #{@snapshot.source_id} from " \
            "#{@snapshot.target_id} committed, but follow-up #{name} failed: #{message}"
          )
        end
      end
    end
  end
end
