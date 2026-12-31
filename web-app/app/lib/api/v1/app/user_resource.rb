# frozen_string_literal: true

module Api
  module V1
    module App
      # The signed-in reader, as the app is told about them.
      class UserResource
        include Alba::Resource

        attributes :id, :name, :email

        attribute :provider do |user|
          user.external_provider
        end
      end
    end
  end
end
