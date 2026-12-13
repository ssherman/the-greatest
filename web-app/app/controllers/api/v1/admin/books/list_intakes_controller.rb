# frozen_string_literal: true

module Api
  module V1
    module Admin
      module Books
        # POST /api/v1/admin/list_intakes/claims      -- {limit?, list_id?}: lease unapproved lists to audit
        # POST /api/v1/admin/list_intakes/:id/reject  -- {lease_token, reason, duplicate_of_list_id?}
        # POST /api/v1/admin/list_intakes/:id/skip    -- {lease_token, reason}: hand the list to a person
        # POST /api/v1/admin/list_intakes/:id/renew   -- {lease_token}: push the lease out
        #
        # The agent side of the unapproved-lists queue. The rules live in Services::Lists::Intake; this
        # parses, authorizes and maps Results: :conflict is a 409, :invalid a 422, a body field of the wrong
        # type a 400. `:id` is the list id. Root-anchor every ::Books:: reference in this namespace.
        class ListIntakesController < BaseController
          include ::Api::V1::Admin::StrictIds
          include ::Api::JsonBody

          require_scope "books:admin:write"

          def claim
            return forbidden_update(::Books::List.new) unless allowed?(::Books::List.new)

            body = body_for(%w[limit list_id]) or return
            limit = body["limit"]
            max = ::Services::Lists::Intake::Queue::MAX_LIMIT
            limit = 1 if limit.nil?
            return bad_body("limit must be an integer from 1 to #{max}") unless limit.is_a?(Integer) && (1..max).cover?(limit)

            list_id = body["list_id"]
            return bad_body("list_id must be an integer") unless list_id.nil? || list_id.is_a?(Integer)

            if list_id && !::Books::List.exists?(id: list_id)
              return render_problem(::Api::Problem.new(:not_found, detail: "No books list #{list_id}."))
            end

            result = ::Services::Lists::Intake::Queue.claim(user: current_principal.user, limit: limit, list_id: list_id)
            return failed(result) unless result.success?

            data = result.data
            log("claim", "claimed=#{data[:items].size}")
            render json: {
              data: data[:items].map { |list| ListFullResource.for(list.reload) },
              # The queue's own count, also for a one-list claim, which the core narrows to that list.
              meta: {lease_token: data[:lease_token], lease_expires_at: data[:lease_expires_at],
                     remaining: ::Services::Lists::Intake::Queue.waiting_count}
            }
          end

          def reject
            list = find_list or return
            body = body_for(%w[lease_token reason duplicate_of_list_id], required: true) or return
            return bad_body("lease_token and reason must be strings") unless strings?(body, "lease_token", "reason")

            duplicate = body["duplicate_of_list_id"]
            return bad_body("duplicate_of_list_id must be an integer") unless duplicate.nil? || duplicate.is_a?(Integer)

            result = ::Services::Lists::Intake::Reject.call(list: list, user: current_principal.user, reason: body["reason"],
              lease_token: body["lease_token"], duplicate_of_list_id: duplicate, via: "api")
            respond_with_list(result, "reject")
          end

          def skip
            list = find_list or return
            body = body_for(%w[lease_token reason], required: true) or return
            return bad_body("lease_token and reason must be strings") unless strings?(body, "lease_token", "reason")

            result = ::Services::Lists::Intake::Skip.call(list: list, user: current_principal.user, reason: body["reason"],
              lease_token: body["lease_token"], via: "api")
            respond_with_list(result, "skip")
          end

          def renew
            list = find_list or return
            body = body_for(%w[lease_token], required: true) or return
            return bad_body("lease_token must be a string") unless strings?(body, "lease_token")

            result = ::Services::Lists::Intake::Renew.call(list: list, lease_token: body["lease_token"])
            return failed(result) unless result.success?

            log("renew", "list_id=#{list.id}")
            render json: {data: {list_id: list.id, lease_expires_at: result.data[:lease_expires_at]}}
          end

          private

          def allowed?(list) = ::Books::ListPolicy.new(current_principal.user, list).update?

          def forbidden_update(list)
            detail = list.persisted? ? "Your account may not edit list #{list.id}." : "Your account may not edit lists."
            render_problem(::Api::Problem.new(:forbidden, detail: detail))
          end

          def strings?(body, *keys) = keys.all? { |key| body[key].is_a?(String) }

          # The JSON object, {} for a blank body unless `required`; nil after rendering the 400 or 422.
          def body_for(allowed, required: false)
            return {} if request.raw_post.to_s.strip.empty? && !required

            body = json_body
            if body.nil?
              bad_body("The body must be a JSON object.")
              return
            end

            unknown = body.keys - allowed
            if unknown.any?
              render_problem(::Api::Problem.new(:unprocessable, detail: "Unknown field#{"s" if unknown.size > 1}: #{unknown.join(", ")}. Accepted: #{allowed.join(", ")}."))
              return
            end

            body
          end

          def find_list
            list = ::Books::List.find_by(id: parse_id(params[:id]))
            unless list
              render_problem(::Api::Problem.new(:not_found, detail: "No books list #{params[:id]}."))
              return
            end
            unless allowed?(list)
              forbidden_update(list)
              return
            end
            list
          end

          def respond_with_list(result, action)
            return failed(result) unless result.success?

            log(action, "list_id=#{result.data.id}")
            render json: {data: ListFullResource.for(result.data.reload)}
          end

          def failed(result)
            error = result.errors.first
            kind = (error[:code] == :conflict) ? :conflict : :unprocessable
            render_problem(::Api::Problem.new(kind, detail: error[:detail]))
          end

          def log(action, subject)
            Rails.logger.info("event=api_admin_list_intake_#{action} #{subject} token_id=#{current_principal.token.id} " \
              "token_kind=#{current_principal.token_kind} user_id=#{current_principal.user.id}")
          end
        end
      end
    end
  end
end
