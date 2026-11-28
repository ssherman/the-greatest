module BuyLinks
  module Stores
    class Amazon
      def self.display_name = "Amazon"

      def self.url_for(code)
        "https://www.amazon.com/dp/#{code}?tag=#{ENV["AMAZON_PRODUCT_API_PARTNER_KEY"]}"
      end
    end
  end
end
