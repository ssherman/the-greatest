# frozen_string_literal: true

module Api
  module V1
    module Admin
      module Books
        # POST /api/v1/admin/fetch_page -- body {url, format?}
        #
        # Fetches one public page through the page fetcher and returns it as simplified HTML, text or
        # raw HTML (Services::PageContent). No domain data is read or written, so it sits under
        # Admin::Books only because every admin endpoint does; it needs the admin read scope. It is a
        # POST because it does work outside our servers.
        #
        # openlibrary.org (Ref.host?, on the normalized host) is not fetched: a 422 whose detail names
        # the Open Library tool to call instead. Those tools read the project's own data service.
        #
        # Our own sites (Api::Host.own?, on the normalized host) are not fetched either: a 422 whose
        # detail names the admin tools. A page of ours shows the record the agent is checking back to
        # it, so it is never evidence, and agents were reading them as if it were (263 fetches of
        # thegreatestbooks.org in 72 hours, fetcher log 2026-12-29).
        #
        # Fetcher failures: the fetcher refusing the address is a 422; the fetcher answering but not
        # getting the page is a 502; the fetcher being unreachable or unhealthy is a 503. None of them is
        # a 500. The call is interactive: it gets the fetcher's reserved browser slot and bypasses the
        # circuit breaker the bulk jobs share, so an open breaker never produces a 503 here. One log
        # line per call, requests rejected before the fetch included, names the host and never the
        # full URL. A call can take up to about a minute (the client's budget plus its read padding).
        class FetchPagesController < BaseController
          include ::Api::JsonBody

          FETCH_TIMEOUT_MS = 45_000
          ALLOWED = %w[url format].freeze
          GOODREADS_HOST = /(\A|\.)goodreads\.com\z/i
          NOT_FETCHED = "fetch_page does not fetch openlibrary.org."
          # The refusal is read by an agent, so a path segment is repeated back only when it has an ISBN's shape.
          ECHOABLE_ISBN = /\A[0-9Xx-]{10,17}\z/
          ALL_TOOLS = "Use get_open_library_record, list_open_library_editions, list_open_library_author_works " \
            "or find_open_library_by_identifier."
          OWN_SITE = "fetch_page does not fetch our own sites. A page of ours only shows our own record back to you, " \
            "so it is not evidence. Read our records with get_admin_book, get_admin_author, get_admin_list, " \
            "search_admin_books, search_admin_authors and search_admin_lists, and look for evidence on other sites."
          OWN_SEARCH = " For anything the tools do not hold or cannot answer (a cover, a table of contents, a biography, " \
            "a recent edit), open the page with your own web search."

          def create
            body = json_body
            return reject_bad("The body must be a JSON object.") if body.nil?

            unknown = body.keys - ALLOWED
            if unknown.any?
              log("-", "-", "rejected", 422)
              return unknown_fields(unknown, ALLOWED)
            end

            url = body["url"]
            return reject_bad("url is required and must be a string") unless url.is_a?(String) && url.strip.present?

            format = body.fetch("format", "simplified")
            unless ::Services::PageContent::FORMATS.include?(format)
              return reject_unprocessable("format must be one of #{::Services::PageContent::FORMATS.join(", ")}")
            end

            host = http_host(url.strip) or return reject_unprocessable("url must be an absolute http or https URL")
            return refuse_open_library(url.strip, host, format) if open_library?(url.strip)
            return refuse_own_site(host, format) if own_site?(url.strip)

            page = fetch(url.strip, host, format) or return
            content = ::Services::PageContent.call(html: page.html, format: format).data
            log(host, format, "ok", page.status)
            render json: {data: {url: page.url, final_url: page.final_url, status: page.status, title: page.title,
                                 format: format, content: content[:content], length: content[:length],
                                 truncated: content[:truncated]}}
          end

          private

          # The URL's host when it is an absolute http(s) URL with one; nil otherwise. The parse is
          # lenient on purpose (accented paths, spaces and brackets are an agent's everyday URLs); the
          # URL goes to the fetcher exactly as sent, and whether the address is public is its check.
          def http_host(url)
            uri = Addressable::URI.parse(url)
            uri.host.presence if %w[http https].include?(uri.scheme&.downcase)
          rescue Addressable::URI::InvalidURIError
            nil
          end

          def reject_bad(detail)
            log("-", "-", "rejected", 400)
            bad_body(detail)
          end

          def reject_unprocessable(detail)
            log("-", "-", "rejected", 422)
            unprocessable(detail)
          end

          # Only for a URL http_host has accepted. normalized_host reads other spellings of a host
          # (openlibrary%2Eorg) as the host itself.
          def open_library?(url)
            ::Books::OpenLibrary::Ref.host?(Addressable::URI.parse(url).normalized_host)
          end

          # As open_library?: only for a URL http_host has accepted, and on the normalized host.
          def own_site?(url)
            ::Api::Host.own?(Addressable::URI.parse(url).normalized_host)
          end

          def refuse_own_site(host, format)
            log(host, format, "refused_host", 422)
            unprocessable(OWN_SITE)
          end

          def refuse_open_library(url, host, format)
            log(host, format, "refused_host", 422)
            unprocessable("#{NOT_FETCHED} #{open_library_tool(url)}#{OWN_SEARCH}")
          end

          # Which tool answers for this URL. A URL Ref cannot read, or an isbn path that holds no ISBN,
          # gets all of them.
          def open_library_tool(url)
            ref = ::Books::OpenLibrary::Ref.parse(url)
            if ref.kind == :isbn
              return ALL_TOOLS unless ECHOABLE_ISBN.match?(ref.key)

              return "Call find_open_library_by_identifier with type `isbn` and value `#{ref.key}`."
            end

            "Call get_open_library_record with this URL as `ref`. For a work's editions use " \
              "list_open_library_editions, and for an author's works list_open_library_author_works."
          rescue ::Books::OpenLibrary::Ref::Invalid
            ALL_TOOLS
          end

          # The Page, or nil after rendering the problem.
          def fetch(url, host, format)
            PageFetcher::Client.new(priority: :interactive).fetch(url, timeout_ms: FETCH_TIMEOUT_MS, **wait_for(url, host))
          rescue PageFetcher::Exceptions::ClientError => e
            log(host, format, "refused", e.status_code)
            unprocessable("The page fetcher refused the URL: #{e.message}")
          rescue PageFetcher::Exceptions::UpstreamError => e
            page_failed(host, format, e)
          rescue PageFetcher::Exceptions::ServerError => e
            return page_failed(host, format, e) if PageFetcher::Exceptions::PAGE_FAILURE_CODES.include?(e.error_code)

            unavailable(host, format, e)
          rescue PageFetcher::Exceptions::Error => e
            unavailable(host, format, e)
          end

          # Goodreads can answer first with a near-empty page (a 202) that checks the browser and then loads the
          # real one, which streams in. Waiting for the end of the real page gets past both. A search page sends
          # its footer before its results, so it waits for those, as the enrichment jobs do. A page with neither
          # is still returned, after the fetch budget.
          def wait_for(url, host)
            return {} unless GOODREADS_HOST.match?(host)

            search = Addressable::URI.parse(url).path.to_s.delete_suffix("/") == "/search"
            {wait_for_selector: search ? Rails.application.config.x.goodreads.search_wait_for_selector : "footer"}
          end

          def page_failed(host, format, error)
            log(host, format, "page_failed", error.status_code)
            render_problem(::Api::Problem.new(:bad_gateway, detail: "The page fetcher could not get the page: #{error.message}"))
            nil
          end

          def unavailable(host, format, error)
            log(host, format, "fetcher_unavailable", error.class.name.demodulize)
            render_problem(::Api::Problem.new(:service_unavailable, detail: "The page fetcher is unavailable (#{error.class.name.demodulize}). Retry shortly."))
            nil
          end

          def unprocessable(detail)
            render_problem(::Api::Problem.new(:unprocessable, detail: detail))
            nil
          end

          def log(host, format, outcome, status)
            Rails.logger.info("event=api_admin_fetch_page token_id=#{current_principal.token.id} " \
              "user_id=#{current_principal.user.id} host=#{host} format=#{format} outcome=#{outcome} status=#{status}")
          end
        end
      end
    end
  end
end
