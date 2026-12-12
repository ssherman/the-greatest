module BuyLinks
  module Stores
    class Amazon
      def self.display_name = "Amazon"

      # The bare 10-character ASIN, or nil when raw is not one.
      def self.normalize_code(raw)
        code = raw.to_s.strip.upcase
        code if code.match?(/\A[A-Z0-9]{10}\z/)
      end

      # Exactly the shape of the detailPageURL the Creators API returns. Amazon
      # asks that API links go back unedited: linkCode=osi is how a sale is
      # credited to the API, and that credit sets the account's daily call
      # allowance (and keeps API access at all).
      def self.url_for(code)
        "https://www.amazon.com/dp/#{code}?tag=#{ENV["AMAZON_PRODUCT_API_PARTNER_KEY"]}&linkCode=osi&th=1&psc=1"
      end
    end
  end
end
