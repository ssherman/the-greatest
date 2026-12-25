# frozen_string_literal: true

module Api
  module V1
    module Admin
      # POST /api/v1/admin/corrections              -- {book_id, notes, sources, queue}: an agent files a correction it cannot make
      # POST /api/v1/admin/corrections/claims       -- {limit}: lease a batch of corrections to decide
      # GET  /api/v1/admin/corrections/:id          -- one correction with its fields' old, current and proposed values
      # POST /api/v1/admin/corrections/:id/resolve  -- {lease_token, accepted, note}: write the accepted fields
      # POST /api/v1/admin/corrections/:id/reject   -- {lease_token, note}: write nothing, close it
      # POST /api/v1/admin/corrections/:id/skip     -- {lease_token, reason}: hand it to a person
      #
      # The agent side of the reader corrections queue. Every rule lives in Services::Corrections, shared with
      # the admin page; this controller parses, authorizes and maps Results: :conflict (a lost lease, a row
      # already decided) is a 409, :invalid a 422. A body field of the wrong type is a 400. Scopes follow the
      # request's domain, and a correction is only found within that domain's correctable types.
      # Root-anchor every model: Services::Books and Api::V1::Admin::Books shadow a bare Books::.
      class CorrectionsController < ::Api::V1::BaseController
        include ::Api::V1::Admin::StrictIds
        include ::Api::JsonBody

        VIA = "api"
        WRITE_ACTIONS = %w[create claim resolve reject skip].freeze

        # The books declaration, which is what the OpenAPI document and its contract test read. The instance
        # reader below answers per request domain, so another domain's tokens would be checked against its own scopes.
        require_scopes create: "books:admin:write", claim: "books:admin:write", show: "books:admin:read", resolve: "books:admin:write",
          reject: "books:admin:write", skip: "books:admin:write"

        before_action :set_acting_user
        before_action :require_write_access!, only: WRITE_ACTIONS

        # 201 a new row, 200 folded into the book's open agent-filed row. Sends no mail.
        def create
          body = required_body
          book_id = parse_id(body["book_id"])
          invalid!("book_id must be a positive integer") unless book_id
          notes = string_field!("notes")
          sources = body["sources"]
          invalid!("sources must be an array of strings") unless sources.is_a?(Array) && sources.all?(String)
          queue = body["queue"]
          invalid!("queue must be a string") unless queue.nil? || queue.is_a?(String)
          unless queue.nil? || ::Services::Corrections::AgentFiling::QUEUE_KEYS.include?(queue)
            invalid!("queue must be one of #{::Services::Corrections::AgentFiling::QUEUE_KEYS.join(", ")}")
          end

          book = find_book(book_id)
          return if performed?

          result = ::Services::Corrections::AgentFiling.call(book: book, notes: notes, sources: sources, queue: queue, user: acting_user)
          unless result.success?
            code = (result.data[:reason] == :conflict) ? :conflict : :unprocessable
            return render_problem(::Api::Problem.new(code, detail: result.errors.first))
          end

          correction = result.data[:correction]
          log("create", "correction_id=#{correction.id} book_id=#{book.id} appended=#{result.data[:appended]}")
          render json: {data: {id: correction.id, appended: result.data[:appended]}}, status: result.data[:appended] ? :ok : :created
        end

        def claim
          result = ::Services::Corrections::Queue.claim(user: acting_user, domain: Current.domain, limit: claim_limit)
          return render_failure(result) unless result.success?

          data = result.data
          log("claim", "claimed=#{data[:items].size}")
          render json: {
            data: ::Api::V1::Admin::CorrectionResource.collection(data[:items]),
            meta: {lease_token: data[:lease_token], lease_expires_at: data[:lease_expires_at], remaining: data[:remaining]}
          }
        end

        def show
          correction = find_correction
          return if performed?

          render json: {data: ::Api::V1::Admin::CorrectionResource.one(correction)}
        end

        def resolve
          correction = find_correction(live: true)
          return if performed?

          lease_token = string_field!("lease_token")
          note = string_field!("note")
          accepted = required_body["accepted"]
          invalid!("accepted must be a JSON object") unless accepted.nil? || accepted.is_a?(Hash)

          result = ::Services::Corrections::Applier.call(correction: correction, accepted: accepted || {}, admin: acting_user,
            note: note, via: VIA, lease_token: lease_token)
          render_correction(result, "resolve", correction)
        end

        def reject
          correction = find_correction(live: true)
          return if performed?

          lease_token = string_field!("lease_token")
          note = string_field!("note")

          result = ::Services::Corrections::Reject.call(correction: correction, user: acting_user, note: note, via: VIA,
            lease_token: lease_token)
          render_correction(result, "reject", correction)
        end

        def skip
          correction = find_correction(live: true)
          return if performed?

          lease_token = string_field!("lease_token")
          reason = string_field!("reason")

          result = ::Services::Corrections::Skip.call(correction: correction, user: acting_user, reason: reason, via: VIA,
            lease_token: lease_token)
          render_correction(result, "skip", correction)
        end

        private

        # Scopes follow the request's domain (set before this runs), so the map is built per request.
        def action_scopes
          read = "#{Current.domain}:admin:read"
          write = "#{Current.domain}:admin:write"
          {"create" => write, "claim" => write, "show" => read, "resolve" => write, "reject" => write, "skip" => write}
        end

        # Lets mergers record who acted (see Current).
        def set_acting_user
          Current.acting_user = current_principal.user
          Current.acting_via = "api"
        end

        def acting_user = current_principal.user

        # Admin or editor, or a role that writes in this domain; the same rule as Admin::DomainScopedAuth.
        def require_write_access!
          user = acting_user
          return if user.admin? || user.editor? || user.can_write_in_domain?(Current.domain)

          render_problem(::Api::Problem.new(:forbidden, detail: "Your account may not change corrections"))
        end

        # `live` also answers 404 for a correction whose record no longer exists: there is nothing to decide.
        def find_correction(live: false)
          types = ::Services::Corrections::TypeRegistry.types_for_domain(Current.domain)
          correction = ::Correction.where(correctable_type: types).find_by(id: parse_id(params[:id]))
          correction = nil if live && correction&.correctable.nil?
          correction || render_problem(::Api::Problem.new(:not_found, detail: "No correction #{params[:id]}."))
        end

        # A book is only found when the request's domain has books as correctable records.
        def find_book(id)
          types = ::Services::Corrections::TypeRegistry.types_for_domain(Current.domain)
          book = ::Books::Book.find_by(id: id) if types.include?("Books::Book")
          book || render_problem(::Api::Problem.new(:not_found, detail: "No book #{id}."))
        end

        def required_body = @required_body ||= json_body || invalid!("The body must be a JSON object.")

        def invalid!(detail) = raise(::Api::Page::InvalidParameter, detail)

        # Absent or null is the default; anything but an integer in range is a 400.
        def claim_limit
          body = request.raw_post.blank? ? {} : required_body
          limit = body["limit"]
          return ::Services::WorkQueue::Claim::DEFAULT_LIMIT if limit.nil?

          max = ::Services::WorkQueue::Claim::MAX_LIMIT
          invalid!("limit must be an integer from 1 to #{max}") unless limit.is_a?(Integer) && (1..max).cover?(limit)
          limit
        end

        def string_field!(key)
          value = required_body[key]
          invalid!("#{key} must be a string") unless value.is_a?(String)

          value
        end

        def render_correction(result, action, correction)
          return render_failure(result) unless result.success?

          log(action, "correction_id=#{correction.id}")
          render json: {data: ::Api::V1::Admin::CorrectionResource.one(result.data)}
        end

        def render_failure(result)
          error = result.errors.first
          code = (error[:code] == :conflict) ? :conflict : :unprocessable
          render_problem(::Api::Problem.new(code, detail: error[:detail]))
        end

        def log(action, subject)
          Rails.logger.info("event=api_admin_correction_#{action} #{subject} user_id=#{acting_user.id} token_id=#{current_principal.token.id}")
        end
      end
    end
  end
end
