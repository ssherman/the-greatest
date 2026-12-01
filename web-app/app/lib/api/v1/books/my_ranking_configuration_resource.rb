# frozen_string_literal: true

module Api
  module V1
    module Books
      # One of the token holder's own rankings, as the manage endpoints present
      # it. Key order here IS the order in config/api/v1/openapi.yaml.
      #
      # `kind` comes from the registry entry (params[:entry]) so a second kind
      # joins by adding an entry, not by editing this class. `list_count` is a
      # param the controller batches per page (`fetch`: a caller that forgets
      # it fails loudly). The :full trait adds the whole penalty catalogue and
      # what is left of today's recalculation cap, both settled by the
      # controller.
      #
      # `api_url` is where this ranking is managed; the results themselves are
      # read through the shared ranking-configuration endpoints, which answer
      # for an owner's private ranking: books_api_url and lists_api_url.
      class MyRankingConfigurationResource
        include Alba::Resource

        attributes :id, :name, :description

        attribute :shared do |configuration|
          configuration.user_shared
        end

        attribute :kind do
          params.fetch(:entry).kind
        end

        attributes :refresh_status, :needs_refresh

        attribute :last_refreshed_at do |configuration|
          configuration.last_refreshed_at&.utc&.iso8601
        end

        attributes :last_refresh_error

        attribute :list_count do
          params.fetch(:list_count)
        end

        attribute :settings do |configuration|
          ::RankingConfiguration::RANKING_SETTINGS.index_with do |key|
            value = configuration.public_send(key)
            value.is_a?(BigDecimal) ? value.to_f : value
          end
        end

        attribute :url do |configuration|
          "#{::Api::Host.base_url}/rc/#{configuration.id}"
        end

        attribute :api_url do |configuration|
          "#{::Api::Host.base_url}/api/v1/my/ranking_configurations/#{configuration.id}"
        end

        attribute :books_api_url do |configuration|
          "#{::Api::Host.base_url}/api/v1/ranking_configurations/#{configuration.id}/books"
        end

        attribute :lists_api_url do |configuration|
          "#{::Api::Host.base_url}/api/v1/ranking_configurations/#{configuration.id}/lists"
        end

        trait :full do
          attribute :penalties do
            params.fetch(:penalties)
          end

          attribute :refreshes_remaining do
            params.fetch(:refreshes_remaining)
          end
        end
      end
    end
  end
end
