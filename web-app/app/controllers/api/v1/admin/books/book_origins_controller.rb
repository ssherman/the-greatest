# frozen_string_literal: true

module Api
  module V1
    module Admin
      module Books
        # POST /api/v1/admin/books/:id/origin -- body {country}
        #
        # Gives a book exactly one origin, replacing every country it has. The country is
        # matched by name or slug, ignoring case and surrounding whitespace, with no aliases
        # on purpose: a merged-away name must fail. Unknown and Multiple are allowed answers.
        # 200 for every successful call; `changed` says whether anything was written.
        # Root-anchor every ::Books:: reference in this namespace.
        class BookOriginsController < BaseController
          include ::Api::JsonBody
          include ::Api::V1::Admin::StrictIds

          require_scopes create: "books:admin:write"

          ALLOWED = %w[country].freeze
          # Placeholder rows left from old data; only unknown and multiple are valid answers.
          JUNK_SLUGS = %w[mulitple mixed].freeze

          def create
            body = json_body
            return bad_body("The body must be a JSON object.") if body.nil?

            unknown = body.keys - ALLOWED
            return bad_body("Unknown field#{"s" if unknown.size > 1}: #{unknown.join(", ")}. Accepted fields: #{ALLOWED.join(", ")}.") if unknown.any?

            value = body["country"]
            return bad_body("country is required and must be a non-empty string.") unless value.is_a?(String) && value.strip.present?

            book = ::Books::Book.find_by(id: parse_id(params[:id]))
            return render_problem(::Api::Problem.new(:not_found, detail: "No book #{params[:id]}.")) if book.nil?
            return render_problem(::Api::Problem.new(:forbidden, detail: "Your account may not change this book.")) unless ::Books::BookPolicy.new(current_principal.user, book).update?

            country = ::Books::Country.where("lower(name) = :v OR slug = :v", v: value.strip.downcase).first
            if country.nil?
              log("unknown_country", book)
              return render_problem(::Api::Problem.new(:unprocessable,
                detail: "No country #{value.strip.inspect}. Use a name from the allowed list: an existing country name, Unknown or Multiple. Nothing changed."))
            end

            if JUNK_SLUGS.include?(country.slug)
              log("junk_placeholder", book)
              return render_problem(::Api::Problem.new(:unprocessable,
                detail: "#{country.name.inspect} is not an allowed answer. Use Unknown or Multiple. Nothing changed."))
            end

            result = ::Services::Books::Origin::Replace.call(book: book, country: country)
            log(result.data[:changed] ? "changed" : "unchanged", book)
            render json: {data: {book_id: book.id}.merge(result.data)}
          end

          private

          def log(outcome, book)
            Rails.logger.info("event=api_admin_book_origin outcome=#{outcome} token_id=#{current_principal.token.id} " \
              "token_kind=#{current_principal.token_kind} user_id=#{current_principal.user.id} book_id=#{book.id}")
          end
        end
      end
    end
  end
end
