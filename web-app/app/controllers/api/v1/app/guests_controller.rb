# frozen_string_literal: true

module Api
  module V1
    module App
      # POST /api/v1/app/guest: a guest pass for an install nobody is signed in on.
      class GuestsController < BaseController
        before_action -> { enforce_ip_window!(:app_guest_pass) }

        def create
          pass = ::Services::Api::GuestPasses.issue

          render json: {data: {token: pass[:token], expires_at: pass[:expires_at].utc.iso8601}}, status: :created
        end
      end
    end
  end
end
