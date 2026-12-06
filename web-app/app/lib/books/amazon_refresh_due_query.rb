# frozen_string_literal: true

module Books
  # Ids of books whose Amazon data is due a refresh, in the order to refresh them:
  # ranked books first (best rank first), and unranked books (most-listed first)
  # only to fill whatever the ranked ones leave of the limit. Strict priority, so a large unranked
  # backlog can never delay a ranked book.
  #
  # Returns ids rather than a relation: find_each discards ORDER BY, and a
  # batch of ids is small.
  class AmazonRefreshDueQuery
    def initialize(limit:, now: Time.current)
      @limit = limit
      @now = now
    end

    def call
      ranked = ranked_due.limit(@limit).pluck(:id)
      return ranked if ranked.size >= @limit

      ranked + unranked_due.limit(@limit - ranked.size).pluck(:id)
    end

    private

    def settings
      Rails.configuration.x.buy_links
    end

    def due
      cutoff = @now - settings.refresh_interval
      first_pass = settings.first_pass_cutoff
      scope = if first_pass
        ::Books::Book.where(
          "books_books.amazon_enriched_at IS NULL OR books_books.amazon_enriched_at < ? OR books_books.amazon_enriched_at < ?",
          cutoff, first_pass
        )
      else
        ::Books::Book.where("books_books.amazon_enriched_at IS NULL OR books_books.amazon_enriched_at < ?", cutoff)
      end
      # A book created within the last day is still in the import workflow, which
      # enriches it; refreshing it too would double the spend and fight for its lock.
      scope.where("books_books.created_at < ?", @now - 1.day)
    end

    def ranked_items
      configuration = ::Books::RankingConfiguration.default_primary
      RankedItem
        .where(ranking_configuration_id: configuration&.id, item_type: "Books::Book")
        .where.not(rank: nil)
    end

    def ranked_due
      due.joins(:ranked_items)
        .merge(ranked_items)
        .order("ranked_items.rank ASC", "books_books.id ASC")
    end

    def unranked_due
      due.where.not(id: ranked_items.select(:item_id))
        .order("books_books.user_list_users_count DESC", "books_books.id ASC")
    end
  end
end
