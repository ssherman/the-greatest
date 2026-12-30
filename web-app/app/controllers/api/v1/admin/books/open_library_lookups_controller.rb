# frozen_string_literal: true

module Api
  module V1
    module Admin
      module Books
        # GET /api/v1/admin/open_library/record?ref=  -- one work, edition or author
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
          ISBN_DETAIL = "This is an ISBN link. Call find_open_library_by_identifier with type `isbn` and the value."
          UNAVAILABLE_DETAIL = "The Open Library data service is unavailable. Retry shortly."
          REJECTED_DETAIL = "The Open Library data service rejected the value."

          def record
            text = text_param!(:ref, required: true, max_length: REF_LIMIT)
            ref = parse_ref("record", text) or return
            return refuse("record", "-", ISBN_DETAIL) if ref.kind == :isbn

            with_service("record", ref.kind) do
              value = lookup.public_send(ref.kind, ref.key)
              render json: {data: resource.public_send(ref.kind, value),
                            meta: {source_version: resource.dump_date(value.source_version)}}
            end
          end

          private

          def lookup = @lookup ||= ::Books::OpenLibrary::AdminLookup.new

          def resource = ::Api::V1::Admin::OpenLibraryResource

          # The Ref, or nil after rendering the 422.
          def parse_ref(op, text)
            ::Books::OpenLibrary::Ref.parse(text)
          rescue ::Books::OpenLibrary::Ref::Invalid => e
            refuse(op, "-", e.message)
          end

          # Runs the block, which calls the service and renders the answer. Turns
          # what can go wrong into a problem and writes the call's one log line.
          def with_service(op, kind)
            yield
            log(op, kind, "ok", response.status)
          rescue ::Books::OpenLibrary::Ref::Invalid => e
            refuse(op, kind, e.message)
          rescue ::Books::OpenLibrary::Exceptions::NotFoundError
            problem(op, kind, "not_found", :not_found, "Open Library's dump has no such record.")
          rescue ::Books::OpenLibrary::Exceptions::ClientError => e
            return refuse(op, kind, rejection_detail(e)) if e.status_code == 422

            unavailable(op, kind)
          rescue ::Books::OpenLibrary::Exceptions::Error
            unavailable(op, kind)
          end

          def refuse(op, kind, detail) = problem(op, kind, "invalid", :unprocessable, detail)

          def unavailable(op, kind) = problem(op, kind, "unavailable", :service_unavailable, UNAVAILABLE_DETAIL)

          # The service's own `detail` when it is a sentence.
          def rejection_detail(error)
            body = JSON.parse(error.response_body.to_s)
            (body.is_a?(Hash) && body["detail"].is_a?(String)) ? body["detail"] : REJECTED_DETAIL
          rescue JSON::ParserError
            REJECTED_DETAIL
          end

          # Always nil, so a caller can stop on it.
          def problem(op, kind, outcome, code, detail)
            answer = ::Api::Problem.new(code, detail: detail)
            render_problem(answer)
            log(op, kind, outcome, answer.status)
            nil
          end

          def log(op, kind, outcome, status)
            Rails.logger.info("event=api_admin_open_library token_id=#{current_principal.token.id} " \
              "user_id=#{current_principal.user.id} op=#{op} kind=#{kind} outcome=#{outcome} status=#{status}")
          end
        end
      end
    end
  end
end
