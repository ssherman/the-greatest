module BuyLinks
  module Stores
    class BookshopOrg
      def self.display_name = "Bookshop.org"

      # The bare ISBN-13, or nil when raw is not a valid ISBN.
      def self.normalize_code(raw)
        ::Books::Isbn.normalize(raw)&.isbn13
      end

      def self.url_for(code)
        "https://bookshop.org/a/#{Rails.application.config.x.buy_links.bookshop_affiliate_id}/#{code}"
      end
    end
  end
end
