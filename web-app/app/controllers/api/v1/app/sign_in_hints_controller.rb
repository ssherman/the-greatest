# frozen_string_literal: true

module Api
  module V1
    module App
      # POST /api/v1/app/sign_in_hint: which social button an address signs in
      # with. A POST so the address stays out of URLs and their logs.
      class SignInHintsController < BaseController
        MAX_EMAIL_LENGTH = 254

        before_action -> { enforce_ip_window!(:app_sign_in_hint) }

        def create
          render json: {data: ::Services::AuthProviderHint.call(email)}
        end

        private

        # Postgres refuses a null byte, which would otherwise be a 500.
        def email
          value = params[:email]
          raise ::Api::Page::InvalidParameter, "email is required and must be a string" unless value.is_a?(String) && value.present?
          raise ::Api::Page::InvalidParameter, "email must be at most #{MAX_EMAIL_LENGTH} characters" if value.length > MAX_EMAIL_LENGTH
          raise ::Api::Page::InvalidParameter, "email must not contain a null byte" if value.include?("\u0000")

          value
        end
      end
    end
  end
end
