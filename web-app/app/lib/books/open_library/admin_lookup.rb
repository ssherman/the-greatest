# frozen_string_literal: true

require "json"

module Books
  module OpenLibrary
    # The admin API's way into the service. Its circuit breaker is separate
    # from the one the import and verification jobs share, so neither side's
    # failures cut the other off.
    class AdminLookup
      BREAKER_KEY = "books:open_library:admin"

      def initialize(client: nil)
        @client = client || Client.new(breaker: CircuitBreaker.new(key: BREAKER_KEY, failure_threshold: 5, cooldown: 60))
      end

      def work(key)
        lookup { client.work(key) }
      end

      def author(key)
        lookup { client.author(key) }
      end

      def edition(key)
        lookup { client.edition(key) }
      end

      def editions_page(key, limit:, offset:, language: nil, year: nil)
        lookup { client.editions_page(key, limit: limit, offset: offset, language: language, year: year) }
      end

      def author_works_page(key, limit:, offset:)
        lookup { client.author_works_page(key, limit: limit, offset: offset) }
      end

      def identifier_hits(type, value)
        lookup { client.identifier_hits(type, value) }
      end

      private

      attr_reader :client

      # Only the service saying "unknown <thing>" means the record is missing.
      # Telling an admin that a record does not exist because a route is not
      # deployed would be a wrong answer, so every other 404 is an error.
      def lookup
        yield
      rescue Exceptions::NotFoundError => e
        raise if unknown_record?(e.response_body)

        raise Exceptions::RouteMissingError.new("No such route on the service", e.status_code, e.response_body)
      end

      def unknown_record?(body)
        parsed = JSON.parse(body.to_s)
        parsed.is_a?(Hash) && parsed["detail"].is_a?(String) && parsed["detail"].start_with?("unknown ")
      rescue JSON::ParserError
        false
      end
    end
  end
end
