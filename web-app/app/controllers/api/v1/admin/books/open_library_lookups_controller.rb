# frozen_string_literal: true

module Api
  module V1
    module Admin
      module Books
        # GET /api/v1/admin/open_library/record?ref=  -- one work, edition or author
        # GET /api/v1/admin/open_library/editions?work=  -- a work's editions, paged
        # GET /api/v1/admin/open_library/author_works?author=  -- an author's works, paged
        # GET /api/v1/admin/open_library/identifier?type=&value=  -- the works an identifier is on
        #
        # Reads our copy of Open Library's monthly dump through the data service
        # (Books::OpenLibrary::AdminLookup, which has its own circuit breaker). No
        # domain data is read or written; it needs the admin read scope.
        #
        # A record the service lacks is a 404 and a value it rejects a 422. Every
        # other failure to get an answer is a 503, so that an outage or an
        # undeployed route is never read as "no such record".
        class OpenLibraryLookupsController < BaseController
          REF_LIMIT = 2000
          LANGUAGE_LIMIT = 16
          VALUE_LIMIT = 255
          # "isbn" is this API's own: the service knows the two lengths apart.
          TYPES = %w[isbn isbn13 isbn10 oclc lccn asin goodreads].freeze
          ISBN_TYPES_BY_LENGTH = {10 => "isbn10", 13 => "isbn13"}.freeze
          ISBN_LENGTH_DETAIL = "value is not a 10- or 13-character ISBN"
          BARE_VALUE_DETAIL = "value must be the bare identifier, not a URL, and cannot contain a slash. " \
            "For an LCCN, leave off anything after a slash."
          ISBN_DETAIL = "This is an ISBN link. Call find_open_library_by_identifier with type `isbn` and the value."
          UNAVAILABLE_DETAIL = "The Open Library data service is unavailable. This says nothing about whether " \
            "the record exists. Try again in a minute. If it still fails, open the page with your own web search."
          LANGUAGE_DETAIL = "language must be a three-letter MARC code such as `eng`, `fre` or `ger`"
          REJECTED_DETAIL = "The Open Library data service rejected the value."
          NOT_FOUND_DETAIL = "Our copy of Open Library's monthly dump has no such record. Check the key. " \
            "A record added since the dump is not in it, so open the page with your own web search."

          def record
            with_service("record") do
              ref = ::Books::OpenLibrary::Ref.parse(text_param!(:ref, required: true, max_length: REF_LIMIT))
              raise ::Books::OpenLibrary::Ref::Invalid, ISBN_DETAIL if ref.kind == :isbn

              @kind = ref.kind
              value = lookup.public_send(ref.kind, ref.key)
              render json: {data: resource.public_send(ref.kind, value),
                            meta: {source_version: resource.dump_date(value.source_version)}}
            end
          end

          def editions
            with_service("editions", "work") do
              page = requested_page
              language = language_code
              year = ::Api::Page.integer(params[:year], name: "year", default: nil, min: 0, max: 9999)
              work = keyed_ref(:work, :work)

              listing = lookup.editions_page(work.key, limit: page.per_page, offset: page.offset, language: language, year: year)
              render_listing(listing, page, "editions", work: work, filters: {language: language, year: year}) do |edition|
                resource.listed_edition(edition)
              end
            end
          end

          def author_works
            with_service("author_works", "author") do
              page = requested_page
              author = keyed_ref(:author, :author)

              listing = lookup.author_works_page(author.key, limit: page.per_page, offset: page.offset)
              render_listing(listing, page, "author_works", author: author) { |entry| resource.shelf_entry(entry) }
            end
          end

          def identifier
            with_service("identifier") do
              type = enum_param!(:type, TYPES)
              raise ::Api::Page::InvalidParameter, "type is required" if type.nil?

              @kind = type
              value = text_param!(:value, required: true, max_length: VALUE_LIMIT)
              type, value = isbn_by_length(value) if type == "isbn"
              @kind = type
              require_one_path_segment(value)

              listing = lookup.identifier_hits(type, value)
              render json: {data: listing.records.map { |hit| resource.identifier_hit(hit) },
                            meta: {source_version: resource.dump_date(listing.source_version)}}
            end
          end

          private

          # An ISBN as printed, as [service type, bare value].
          def isbn_by_length(value)
            isbn = value.gsub(/[^0-9A-Za-z]/, "").upcase
            type = ISBN_TYPES_BY_LENGTH.fetch(isbn.length) { raise ::Books::OpenLibrary::Ref::Invalid, ISBN_LENGTH_DETAIL }
            [type, isbn]
          end

          # The service takes the value as one path segment. It decodes an escaped
          # slash before routing, and "." and ".." collapse in the URL, so either
          # misses the route and would be answered as an outage.
          def require_one_path_segment(value)
            return unless value.include?("/") || value == "." || value == ".."

            raise ::Books::OpenLibrary::Ref::Invalid, BARE_VALUE_DETAIL
          end

          # The page asked for, validated before the service is called. The total
          # is only known from the service's answer.
          def requested_page = ::Api::Page.from_params(params, total_count: 0)

          # The `language` filter as the service stores it, or nil when not given. The
          # service matches the three-letter code exactly, so anything else would
          # answer as "no editions in that language".
          def language_code
            value = text_param!(:language, required: false, max_length: LANGUAGE_LIMIT)
            return if value.nil?
            raise ::Books::OpenLibrary::Ref::Invalid, LANGUAGE_DETAIL unless value.match?(/\A[A-Za-z]{3}\z/)

            value.downcase
          end

          # The parameter `name` as a Ref, which must be a key or URL of `kind`. A
          # value Ref cannot read gets the same answer as one of another kind: Ref's
          # own message offers keys this parameter would refuse.
          def keyed_ref(name, kind)
            text = text_param!(name, required: true, max_length: REF_LIMIT)
            begin
              ref = ::Books::OpenLibrary::Ref.parse(text)
              return ref if ref.kind == kind
            rescue ::Books::OpenLibrary::Ref::Invalid
              # Answered below.
            end

            raise ::Books::OpenLibrary::Ref::Invalid, "#{name} must be an Open Library #{kind} key or #{kind} URL"
          end

          # `owner` is the one record the list belongs to, as {work: ref} or
          # {author: ref}: it is named in meta and carried by the page links.
          def render_listing(listing, requested, path, filters: {}, **owner, &row)
            name, ref = owner.first
            page = ::Api::Page.new(page: requested.page, per_page: requested.per_page, total_count: listing.total)

            render json: {
              data: listing.records.map(&row),
              meta: page.meta.merge(source_version: resource.dump_date(listing.source_version))
                .merge(name => {key: ref.key, url: ref.url}),
              links: page.links("#{::Api::Host.base_url}/api/v1/admin/open_library/#{path}",
                query: {name => ref.key, **filters}.compact)
            }
          end

          def lookup = @lookup ||= ::Books::OpenLibrary::AdminLookup.new

          def resource = ::Api::V1::Admin::OpenLibraryResource

          # Runs the block, which reads the parameters, calls the service and renders
          # the answer. Turns what can go wrong into a problem and writes the call's
          # one log line. Read parameters inside the block, so a 400 gets its line
          # too; set @kind there when only a parameter says what it is.
          def with_service(op, kind = "-")
            @kind = kind
            yield
            log(op, @kind, "ok", response.status)
          rescue ::Api::Page::InvalidParameter
            log(op, @kind, "invalid", 400)
            raise
          rescue ::Books::OpenLibrary::Ref::Invalid => e
            refuse(op, @kind, e.message)
          rescue ::Books::OpenLibrary::Exceptions::NotFoundError
            problem(op, @kind, "not_found", :not_found, NOT_FOUND_DETAIL)
          rescue ::Books::OpenLibrary::Exceptions::ClientError => e
            return refuse(op, @kind, rejection_detail(e)) if e.status_code == 422

            unavailable(op, @kind, e)
          rescue ::Books::OpenLibrary::Exceptions::Error => e
            unavailable(op, @kind, e)
          end

          def refuse(op, kind, detail) = problem(op, kind, "invalid", :unprocessable, detail)

          def unavailable(op, kind, error)
            problem(op, kind, "unavailable", :service_unavailable, UNAVAILABLE_DETAIL, error: error)
          end

          # The service's own `detail` when it is a sentence.
          def rejection_detail(error)
            body = JSON.parse(error.response_body.to_s)
            (body.is_a?(Hash) && body["detail"].is_a?(String)) ? body["detail"] : REJECTED_DETAIL
          rescue JSON::ParserError
            REJECTED_DETAIL
          end

          # Always nil, so a caller can stop on it.
          def problem(op, kind, outcome, code, detail, error: nil)
            answer = ::Api::Problem.new(code, detail: detail)
            render_problem(answer)
            log(op, kind, outcome, answer.status, error: error)
            nil
          end

          def log(op, kind, outcome, status, error: nil)
            failure = " error=#{error.class.name.demodulize}" if error
            Rails.logger.info("event=api_admin_open_library token_id=#{current_principal.token.id} " \
              "user_id=#{current_principal.user.id} op=#{op} kind=#{kind} outcome=#{outcome} status=#{status}#{failure}")
          end
        end
      end
    end
  end
end
