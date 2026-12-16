# frozen_string_literal: true

require "zlib"

module Services
  module Books
    module GoodreadsPages
      # Fetches one Goodreads book page through the page fetcher, reads it
      # with Books::Goodreads::BookPage, and stores the answer (Goodreads
      # import spec §6). Pacing is Books::Goodreads::FetchPageJob's: this
      # fetches when called.
      #
      # data[:outcome]:
      # - :found, :not_found: stored, and the answer from now on;
      # - :blocked, :unparseable: stored with the HTML for a later look, and
      #   fetched again later; a blocked one stops all fetches for a while;
      # - :unavailable: Goodreads' error page, a timeout, an error of the
      #   fetcher about this one page (an upstream failure, a browser error or
      #   navigation timeout, an unreadable answer); nothing stored, worth
      #   another try, and a count against the book once the tries are spent;
      # - :fetcher_down: the page fetcher cannot fetch at all (its breaker is
      #   open, it is not configured, it refused the request, the connection
      #   was refused or dropped, it answered 5xx with no page-failure code,
      #   or it answered something that is no HTTP status of its own, such as
      #   the redirect to its login when its access token has expired);
      #   nothing stored, and no fault of the book.
      #
      # A legacy row is not an answer, so a plain fetch replaces it, title,
      # authors and all, with what Goodreads says. A blocked or unparseable
      # fetch leaves it as it was and is reported, so the caller can act on it.
      #
      # refresh: true refetches a found page whose row predates the enrichment
      # columns (a legacy row has no HTML at all) and fills them. Nothing the
      # import verified changes: a refetch that does not parse as found leaves
      # the row alone and the answer stays :found, except a blocked or
      # unparseable refetch, which is reported so the caller can act on it.
      #
      # A refresh of a legacy row also replaces series, isbn13, isbn10 and asin.
      # The legacy seed holds series entries with no Goodreads series id (which
      # ApplySeries cannot use) and ISBNs scraped from the legacy site, which
      # Apply would otherwise write under source goodreads.
      #
      # The HTML is gzipped whole onto the private service (spec §6, "HTML
      # storage"): stripping it would be a parser decision of its own.
      class FetchPage
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)
        URL = "https://www.goodreads.com/book/show/%d"
        FETCHER_DOWN = [::PageFetcher::Exceptions::CircuitOpenError, ::PageFetcher::Exceptions::ConfigurationError,
          ::PageFetcher::Exceptions::ClientError].freeze

        def self.call(goodreads_book_id:, client: nil, refresh: false)
          new(goodreads_book_id: goodreads_book_id, client: client, refresh: refresh).call
        end

        def initialize(goodreads_book_id:, client:, refresh:)
          @goodreads_book_id = goodreads_book_id.to_i
          @client = client
          @refresh = refresh
        end

        def call
          fetched = client.fetch(format(URL, @goodreads_book_id), wait_for_selector: config.wait_for_selector,
            timeout_ms: config.fetch_timeout_ms)
          parsed = ::Books::Goodreads::BookPage.parse(html: fetched.html, status: fetched.status)
          ::Books::Goodreads::FetchLog.fetched(target: "book #{@goodreads_book_id}", page: fetched, outcome: parsed.outcome)
          return done(:unavailable) if parsed.outcome == :unavailable

          page = store(parsed, fetched)
          # The row is no answer to this fetch when it kept an older one.
          unanswered = %i[blocked unparseable].include?(parsed.outcome) && (@refresh || page.legacy?)
          done(unanswered ? parsed.outcome : page.outcome.to_sym, page)
        rescue *FETCHER_DOWN => e
          Rails.logger.error("#{self.class.name}: Goodreads #{@goodreads_book_id}: #{e.class}: #{e.message}")
          done(:fetcher_down)
        rescue ::PageFetcher::Exceptions::TimeoutError => e
          log_unavailable(e)
        rescue ::PageFetcher::Exceptions::NetworkError => e
          # Connection refused or dropped: the service is not there.
          Rails.logger.error("#{self.class.name}: Goodreads #{@goodreads_book_id}: #{e.class}: #{e.message}")
          done(:fetcher_down)
        rescue ::PageFetcher::Exceptions::ServerError => e
          return log_unavailable(e) if ::PageFetcher::Exceptions::PAGE_FAILURE_CODES.include?(e.error_code)

          Rails.logger.error("#{self.class.name}: Goodreads #{@goodreads_book_id}: #{e.class}: #{e.message}")
          done(:fetcher_down)
        rescue ::PageFetcher::Exceptions::UpstreamError => e
          log_unavailable(e)
        rescue ::PageFetcher::Exceptions::HttpError => e
          # An answer that is neither 2xx, 4xx nor 5xx: the front door's 302
          # to its login when the access token has expired. Not a page.
          Rails.logger.error("#{self.class.name}: Goodreads #{@goodreads_book_id}: #{e.class}: #{e.message}")
          done(:fetcher_down)
        rescue ::PageFetcher::Exceptions::Error => e
          log_unavailable(e)
        end

        private

        def client = (@client ||= ::PageFetcher::Client.new)

        def log_unavailable(error)
          Rails.logger.warn("#{self.class.name}: Goodreads #{@goodreads_book_id}: #{error.class}: #{error.message}")
          done(:unavailable)
        end

        def config = Rails.application.config.x.goodreads

        # A page another job answered first stands; a blocked or unparseable
        # one is replaced, HTML included, and so is a legacy row once Goodreads
        # has answered.
        def store(parsed, fetched)
          page = ::Books::GoodreadsPage.find_or_initialize_by(goodreads_book_id: @goodreads_book_id)
          return refresh(page, parsed, fetched) if @refresh && page.persisted? && page.outcome_found?
          return page if page.persisted? && page.authoritative?
          return page if page.persisted? && page.legacy? && %i[blocked unparseable].include?(parsed.outcome)

          facts = parsed.facts
          page.assign_attributes(
            source: :fetched, outcome: parsed.outcome, fetched_at: fetched.fetched_at, http_status: fetched.status,
            parser_version: ::Books::Goodreads::BookPage::VERSION,
            title: facts&.title,
            authors: Array(facts&.contributors).map { |c| {"name" => c.name, "role" => c.role, "primary" => c.primary} },
            original_publication_year: facts&.original_publication_year,
            **identity(facts), **enrichment(facts)
          )
          attach_html(page, fetched)
          page.save!
          page
        end

        # Only the enrichment columns, the HTML and the parser version: the
        # verified title and authors stay as the import left them. A legacy row
        # also takes the fresh series and identifiers (see the class comment).
        def refresh(page, parsed, fetched)
          return page unless parsed.outcome == :found

          page.assign_attributes(parser_version: ::Books::Goodreads::BookPage::VERSION, **enrichment(parsed.facts))
          page.assign_attributes(identity(parsed.facts)) if page.legacy?
          attach_html(page, fetched)
          page.save!
          page
        end

        def identity(facts)
          {series: Array(facts&.series).map { |s| {"goodreads_series_id" => s.goodreads_series_id, "title" => s.title, "position" => s.position} },
           isbn13: facts&.isbn13, isbn10: facts&.isbn10, asin: facts&.asin}
        end

        def enrichment(facts)
          {description: facts&.description, genres: Array(facts&.genres), page_count: facts&.page_count,
           format: facts&.format, best_book_id: facts&.best_book_id, cover_url: facts&.cover_url}
        end

        def attach_html(page, fetched)
          page.html.attach(io: StringIO.new(Zlib.gzip(fetched.html)), filename: "goodreads-#{@goodreads_book_id}.html.gz",
            content_type: "application/gzip", identify: false, metadata: {analyzed: true})
        end

        def done(outcome, page = nil)
          Result.new(success?: true, data: {outcome: outcome, page: page}, errors: [])
        end
      end
    end
  end
end
