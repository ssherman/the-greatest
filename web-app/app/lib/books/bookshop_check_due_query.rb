# frozen_string_literal: true

module Books
  # Book ids whose Bookshop.org link is due a stock check: not pinned or hidden,
  # never checked or last checked before the recheck interval. Ranked books come
  # first by rank, the rest by row id, so unranked books are only reached when no
  # ranked book is due.
  class BookshopCheckDueQuery
    def initialize(limit:, now: Time.current)
      @limit = limit
      @now = now
    end

    def call
      ranked = ranked_due.limit(@limit).pluck("buy_links.purchasable_id")
      return ranked if ranked.size >= @limit

      ranked + unranked_due.limit(@limit - ranked.size).pluck(:purchasable_id)
    end

    private

    def due
      settings = Rails.configuration.x.buy_links
      BuyLink
        .where(store: :bookshop_org, purchasable_type: "Books::Book", hidden: false)
        .where(pinned_code: [nil, ""])
        .where("buy_links.checked_at IS NULL OR buy_links.checked_at < ?", @now - settings.bookshop_recheck_interval)
    end

    def ranked_items
      configuration = ::Books::RankingConfiguration.default_primary
      RankedItem
        .where(ranking_configuration_id: configuration&.id, item_type: "Books::Book")
        .where.not(rank: nil)
    end

    def ranked_due
      due
        .joins("INNER JOIN ranked_items ON ranked_items.item_id = buy_links.purchasable_id")
        .merge(ranked_items)
        .order("ranked_items.rank ASC", "buy_links.id ASC")
    end

    def unranked_due
      due.where.not(purchasable_id: ranked_items.select(:item_id)).order(:id)
    end
  end
end
