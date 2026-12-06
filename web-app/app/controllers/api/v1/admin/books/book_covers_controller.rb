# frozen_string_literal: true

module Api
  module V1
    module Admin
      module Books
        # POST /api/v1/admin/books/:id/cover -- body {image_url, source_page_url?}
        #
        # Sets a book's cover from an image URL, replacing any cover (an admin's call is
        # authoritative) and keeping the old image as a non-primary one an admin can restore.
        # Services::Books::Covers::Attach decides: it downloads, checks type and size, and
        # applies the same-URL idempotency. Applied is 201; the same URL already being the
        # cover is 200 with that image; a refused or failed image is 422 naming the reason.
        # Root-anchor every ::Books:: reference in this namespace.
        class BookCoversController < BaseController
          include ::Api::JsonBody
          include ::Api::V1::Admin::StrictIds

          require_scopes create: "books:admin:write"

          ALLOWED = %w[image_url source_page_url].freeze
          URL_LIMIT = 2_000
          SOURCE = "admin_mcp"

          def create
            body = json_body
            return bad_body("The body must be a JSON object.") if body.nil?

            unknown = body.keys - ALLOWED
            return bad_body("Unknown field#{"s" if unknown.size > 1}: #{unknown.join(", ")}. Accepted fields: #{ALLOWED.join(", ")}.") if unknown.any?

            image_url = http_url(body["image_url"], "image_url", required: true)
            return if performed?

            page_url = http_url(body["source_page_url"], "source_page_url", required: false)
            return if performed?

            book = ::Books::Book.find_by(id: parse_id(params[:id]))
            return render_problem(::Api::Problem.new(:not_found, detail: "No book #{params[:id]}.")) if book.nil?
            return render_problem(::Api::Problem.new(:forbidden, detail: "Your account may not change this book.")) unless ::Books::BookPolicy.new(current_principal.user, book).update?

            apply(book, image_url, page_url)
          end

          private

          def apply(book, image_url, page_url)
            metadata = page_url ? {"source_page_url" => page_url} : {}
            result = ::Services::Books::Covers::Attach.call(target: book, source: SOURCE, url: image_url, metadata: metadata, override: true)
            outcome, reason = result.data.values_at(:outcome, :reason)

            # A repeat of the cover already in place is not a new attempt: no ledger row, the existing image is returned.
            return render_existing(book) if outcome == :nothing_to_apply

            record(book, result, image_url, page_url)
            if outcome == :applied
              image = result.data[:image]
              log("applied", book, image.id)
              render json: {data: {book_id: book.id, image_id: image.id, width: result.data[:width], height: result.data[:height],
                                   source: SOURCE, replaced_image_id: result.data[:replaced_image_id]}}, status: :created
            else
              log(outcome, book, nil)
              render_problem(::Api::Problem.new(:unprocessable, detail: "The cover was not set: #{reason}"))
            end
          end

          def render_existing(book)
            image = book.images.primary.order(:id).last
            log("same_url", book, image&.id)
            blob_metadata = image&.file&.blob&.metadata || {}
            render json: {data: {book_id: book.id, image_id: image&.id, width: blob_metadata["width"], height: blob_metadata["height"],
                                 source: image&.metadata&.dig("source"), replaced_image_id: nil}}
          end

          def record(book, result, image_url, page_url)
            outcome, reason = result.data.values_at(:outcome, :reason)
            ::Services::Books::Covers::Ledger.record(
              book: book, mode: :agent, provider: SOURCE,
              outcome: {applied: :applied, failed: :failed}.fetch(outcome, :nothing_to_apply),
              reason: reason || ((outcome == :applied) ? "admin_mcp" : nil),
              facts: {"image_url" => image_url, "source_page_url" => page_url, "width" => result.data[:width],
                      "height" => result.data[:height], "replaced_image_id" => result.data[:replaced_image_id]},
              error: (outcome == :failed) ? reason : nil
            )
          end

          # The string when it is an absolute http(s) URL; otherwise renders a 400 and returns nil.
          def http_url(value, name, required:)
            if value.nil?
              bad_body("#{name} is required.") if required
              return nil
            end

            unless value.is_a?(String) && value.length <= URL_LIMIT
              bad_body("#{name} must be an http or https URL of at most #{URL_LIMIT} characters.")
              return nil
            end
            uri = Addressable::URI.parse(value.strip)
            return value.strip if %w[http https].include?(uri.scheme&.downcase) && uri.host.present?

            bad_body("#{name} must be an absolute http or https URL.")
            nil
          rescue Addressable::URI::InvalidURIError
            bad_body("#{name} must be an absolute http or https URL.")
            nil
          end

          def log(outcome, book, image_id)
            Rails.logger.info("event=api_admin_book_cover outcome=#{outcome} token_id=#{current_principal.token.id} " \
              "token_kind=#{current_principal.token_kind} user_id=#{current_principal.user.id} book_id=#{book.id} image_id=#{image_id}")
          end
        end
      end
    end
  end
end
