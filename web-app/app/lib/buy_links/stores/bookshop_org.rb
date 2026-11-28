module BuyLinks
  module Stores
    class BookshopOrg
      def self.display_name = "Bookshop.org"

      def self.url_for(code)
        "https://bookshop.org/a/#{Rails.application.config.x.buy_links.bookshop_affiliate_id}/#{code}"
      end
    end
  end
end
