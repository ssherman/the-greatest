module BuyLinks
  module Config
    # Parses BOOKS_AMAZON_FIRST_PASS_CUTOFF. A typo must not fail boot on every
    # site, so garbage logs an error and means "no cutoff".
    def self.parse_cutoff(raw)
      return nil if raw.blank?

      Time.iso8601(raw)
    rescue ArgumentError
      Rails.logger.error("[BuyLinks] BOOKS_AMAZON_FIRST_PASS_CUTOFF=#{raw.inspect} is not ISO 8601; ignoring it")
      nil
    end
  end
end
