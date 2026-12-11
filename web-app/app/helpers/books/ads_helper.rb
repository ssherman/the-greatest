module Books
  module AdsHelper
    # Production follows the BOOKS_ADS_ENABLED kill switch. Elsewhere only the
    # tg_ads_dev cookie (set by E2E) turns ads on; production ignores that cookie.
    def books_ads_active?
      if Rails.env.production?
        Rails.application.config.x.books_ads.enabled
      else
        cookies["tg_ads_dev"] == "1"
      end
    end

    def books_ads_page?
      books_ads_active? && ads_eligible_page?
    end
  end
end
