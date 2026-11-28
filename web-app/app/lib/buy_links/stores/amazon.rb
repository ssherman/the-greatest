module BuyLinks
  module Stores
    class Amazon
      def self.display_name = "Amazon"

      # The bare 10-character ASIN, or nil when raw is not one.
      def self.normalize_code(raw)
        code = raw.to_s.strip.upcase
        code if code.match?(/\A[A-Z0-9]{10}\z/)
      end

      def self.url_for(code)
        "https://www.amazon.com/dp/#{code}?tag=#{ENV["AMAZON_PRODUCT_API_PARTNER_KEY"]}"
      end
    end
  end
end
