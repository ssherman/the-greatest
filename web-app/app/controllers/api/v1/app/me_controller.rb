# frozen_string_literal: true

module Api
  module V1
    module App
      # GET /api/v1/app/me: who is signed in to the app.
      class MeController < ::Api::V1::BaseController
        require_scope "books:read"

        before_action :require_app_principal!
        before_action :require_reader!

        def show
          render json: {data: UserResource.new(current_principal.user).to_h}
        end

        private

        # A member's own API token holds books:read too, but the account's email
        # address is not something that scope says it can read.
        def require_app_principal!
          return if current_principal.app?

          render_problem(::Api::Problem.new(:forbidden, detail: "This endpoint is only for the mobile app."))
        end
      end
    end
  end
end
