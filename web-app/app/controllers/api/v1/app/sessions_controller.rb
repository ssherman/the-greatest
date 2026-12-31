# frozen_string_literal: true

module Api
  module V1
    module App
      # Signing in to and out of the mobile app. Signing in trades a Firebase ID
      # token for an app token, by the same rules as AuthController#sign_in.
      class SessionsController < BaseController
        # AuthenticationService's error codes as problem codes. :invalid_token
        # needs its own name: the API already uses that one for a bad bearer.
        PROBLEMS = {
          invalid_token: :invalid_firebase_token,
          unsupported_provider: :unsupported_provider,
          email_verification_required: :email_verification_required,
          ambiguous_account: :ambiguous_account,
          account_lookup_failed: :account_lookup_failed,
          user_creation_failed: :user_creation_failed,
          authentication_failed: :authentication_failed
        }.freeze

        before_action -> { enforce_ip_window!(:app_session) }, only: :create

        def create
          result = ::Services::AuthenticationService.call(
            auth_token: firebase_id_token,
            project_id: Rails.application.config.x.firebase_project_id,
            signup_domain: request.host
          )
          return render_sign_in_failure(result) unless result[:success]

          user = result[:user]
          made = ::Services::Api::AppSessions.create(user: user, client: @app_client, ip: visitor_ip, user_agent: request.user_agent)
          Rails.logger.info("event=api_app_session_created user_id=#{user.id} client=#{@app_client} provider=#{user.external_provider}")

          render json: {
            data: {
              token: made[:secret],
              expires_at: made[:session].expires_at.utc.iso8601,
              user: UserResource.new(user).to_h
            }
          }, status: :created
        end

        # A 204 whatever the bearer was: signing out with a token that is already
        # dead has nothing left to do, and is not an error. One that ends nothing
        # counts on the guest address window, as a dead app token does everywhere
        # else, or made-up tokens would be free database lookups.
        def destroy
          session = ::Services::Api::AppSessions.revoke(bearer_secret)
          if session
            Rails.logger.info("event=api_app_session_ended user_id=#{session.user_id} client=#{session.client}")
          else
            enforce_ip_window!(:app_guest_address)
          end

          head :no_content unless performed?
        end

        private

        def firebase_id_token
          token = params[:firebase_id_token]
          return token if token.is_a?(String) && token.present?

          raise ::Api::Page::InvalidParameter, "firebase_id_token is required and must be a string"
        end

        def render_sign_in_failure(result)
          code = PROBLEMS.fetch(result[:error_code], :authentication_failed)
          render_problem(::Api::Problem.new(code, detail: result[:error]))
        end
      end
    end
  end
end
