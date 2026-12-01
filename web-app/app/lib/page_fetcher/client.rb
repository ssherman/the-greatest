# frozen_string_literal: true

require "faraday"
require "json"

module PageFetcher
  # HTTP client for the page fetcher service in data-sources/ (spec:
  # docs/superpowers/specs/2026-09-26-page-fetcher-service-design.md, §5).
  # Two endpoints (/fetch for rendered pages, /fetch_file for raw bytes), so
  # one class holds the HTTP, the breaker and the error mapping they share.
  # Nothing here knows a browser exists.
  #
  # priority: :bulk (the default) is for Sidekiq jobs and goes through the
  # shared circuit breaker. :interactive is for a person waiting on one call
  # (the admin fetch_page endpoint): it sends X-Fetch-Priority so the service
  # gives it a reserved browser slot, and it bypasses the breaker entirely --
  # never checked, never fed a failure, never reset. The breaker exists to stop
  # a fleet of jobs hammering a dead service; one admin call at a time does not
  # need it, and a dead service answers an admin call quickly anyway.
  class Client
    # Service error codes that describe the site, not the service (spec §2).
    UPSTREAM_ERROR_CODES = %w[upstream_unreachable html_too_large file_too_large].freeze
    # The service answers within the fetch budget plus its 5 s browser-close
    # limit; the rest is margin, so Rails never abandons a fetch in progress.
    READ_TIMEOUT_PADDING = 10
    PRIORITIES = %i[bulk interactive].freeze

    attr_reader :config, :breaker, :connection, :priority

    def initialize(config: nil, breaker: nil, priority: :bulk)
      raise ArgumentError, "priority must be one of #{PRIORITIES.inspect}, got #{priority.inspect}" unless PRIORITIES.include?(priority)

      @priority = priority
      @config = config || Configuration.new
      # Books::OpenLibrary::CircuitBreaker is generic (Redis-backed, keyed);
      # moving it to a shared namespace is a spec §12 carry-forward.
      @breaker = breaker || Books::OpenLibrary::CircuitBreaker.new(key: "page_fetcher", failure_threshold: 5, cooldown: 60)
      @connection = build_connection
    end

    # @return [PageFetcher::Page]
    # @raise [PageFetcher::Exceptions::Error] or a subclass for every failure
    #   this client recognizes. A Redis error from the breaker itself is not
    #   wrapped and escapes as-is (same as the Open Library client).
    def fetch(url, wait_until: "load", wait_for_selector: nil, timeout_ms: 30_000)
      body = {url: url, wait_until: wait_until, timeout_ms: timeout_ms}
      body[:wait_for_selector] = wait_for_selector if wait_for_selector.present?

      perform("/fetch", body, timeout_ms) { |response_body| parse_page(response_body) }
    end

    # The file's bytes as the site sent them, not rendered. Pacing and retries
    # are the caller's job, as for #fetch.
    # @return [PageFetcher::FileResponse]
    # @raise [PageFetcher::Exceptions::Error] or a subclass, as #fetch
    def fetch_file(url, page_url: nil, timeout_ms: 30_000)
      body = {url: url, timeout_ms: timeout_ms}
      body[:page_url] = page_url if page_url.present?

      perform("/fetch_file", body, timeout_ms) { |response_body| parse_file(response_body) }
    end

    private

    def build_connection
      Faraday.new(url: config.base_url) do |conn|
        conn.options.open_timeout = config.open_timeout
        conn.headers["User-Agent"] = config.user_agent
        conn.headers["Accept"] = "application/json"
        conn.headers["X-Fetch-Priority"] = "interactive" if priority == :interactive
        config.access.headers.each { |name, value| conn.headers[name] = value }
        # bodies: false -- a response body is a whole page of HTML (spec §6).
        if config.logger
          conn.response :logger, config.logger, bodies: false do |logger|
            # Faraday logs request headers as `Name: "value"`.
            logger.filter(/(CF-Access-Client-Secret: )"[^"]*"/, '\1"[FILTERED]"')
            # Access answers with a signed CF_Authorization cookie that admits
            # its bearer to the app for a day, without the service token.
            logger.filter(/(CF_Authorization=)[^;"]+/, '\1[FILTERED]')
          end
        end
        conn.adapter Faraday.default_adapter
      end
    end

    # Posts to the path, inside the breaker for bulk calls; the block parses a 200 body.
    def perform(path, body, timeout_ms, &parse)
      read_timeout = timeout_ms / 1000.0 + READ_TIMEOUT_PADDING

      outcome = nil
      guarded { outcome = classify(post(path, body, read_timeout), &parse) }
      raise outcome[:error] if outcome[:error]

      outcome[:result]
    rescue Books::OpenLibrary::Exceptions::CircuitOpenError => e
      raise Exceptions::CircuitOpenError, e.message
    rescue Faraday::TimeoutError => e
      raise Exceptions::TimeoutError.new("Request timed out", e)
    rescue Faraday::ConnectionFailed => e
      raise Exceptions::NetworkError.new("Connection failed: #{e.message}", e)
    rescue Faraday::Error => e
      raise Exceptions::NetworkError.new("Network error: #{e.message}", e)
    end

    # Bulk calls run inside the breaker; interactive calls run bare.
    def guarded(&block)
      (priority == :interactive) ? yield : breaker.call(&block)
    end

    def post(path, body, read_timeout)
      connection.post(path) do |req|
        req.headers["Content-Type"] = "application/json"
        req.body = body.to_json
        req.options.timeout = read_timeout
      end
    end

    # Bulk calls run this inside breaker.call; interactive calls run it directly, with no breaker
    # to feed. Raises what means "the service is unhealthy"
    # (a 5xx other than an upstream code, an unparseable body); returns
    # everything else, so a caller bug (4xx) or a dead site (UpstreamError)
    # finishes the block normally and never trips the breaker.
    def classify(response, &parse)
      case response.status
      when 200..299
        {result: parse.call(response.body)}
      when 400..499
        {error: http_error(Exceptions::ClientError, response)}
      when 500..599
        code, = error_fields(response.body)
        return {error: http_error(Exceptions::UpstreamError, response)} if UPSTREAM_ERROR_CODES.include?(code)

        raise http_error(Exceptions::ServerError, response)
      else
        raise Exceptions::HttpError.new("Unexpected status: #{response.status}", response.status, response.body)
      end
    end

    def http_error(error_class, response)
      code, detail = error_fields(response.body)
      message = [code, detail].compact.join(": ").presence || "HTTP #{response.status}"
      error_class.new(message, response.status, response.body, error_code: code)
    end

    # The service's {"error": code, "detail": text} body (spec §2), or
    # [nil, nil] for anything else; FastAPI's 422 body has no "error" key.
    def error_fields(body)
      parsed = JSON.parse(body.to_s)
      return [nil, nil] unless parsed.is_a?(Hash)

      [parsed["error"], (parsed["detail"] if parsed["detail"].is_a?(String))]
    rescue JSON::ParserError
      [nil, nil]
    end

    # response_body is always nil here: a 200 body is the fetch response,
    # which carries the page's HTML, and keeping it on the exception would
    # let an error tracker store it (spec §6 -- HTML is never logged, cached
    # or stored). A JSON::ParserError's own message is not used either: it
    # quotes the unparseable input.
    def parse_page(body)
      parsed = JSON.parse(body)
      raise Exceptions::ParseError.new("The fetch response is not a JSON object", nil) unless parsed.is_a?(Hash)

      Page.from_response(parsed)
    rescue JSON::ParserError
      raise Exceptions::ParseError.new("The fetch response is not JSON", nil)
    rescue KeyError, ArgumentError => e
      raise Exceptions::ParseError.new("Failed to parse the fetch response: #{e.message}", nil)
    end

    # As parse_page: the body is the file, so it never goes on the exception.
    def parse_file(body)
      parsed = JSON.parse(body)
      raise Exceptions::ParseError.new("The fetch_file response is not a JSON object", nil) unless parsed.is_a?(Hash)

      FileResponse.from_response(parsed)
    rescue JSON::ParserError
      raise Exceptions::ParseError.new("The fetch_file response is not JSON", nil)
    rescue KeyError, ArgumentError => e
      raise Exceptions::ParseError.new("Failed to parse the fetch_file response: #{e.message}", nil)
    end
  end
end
