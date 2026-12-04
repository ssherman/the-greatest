# frozen_string_literal: true

module Api
  module V1
    module Books
      # The author as the API presents it. Compact by default (the index), with a
      # :full trait for show. Key order here IS the order in config/api/v1/openapi.yaml.
      #
      # Not AuthorSummaryResource: that is the {id, slug, name} embedded in a
      # book. This is the author as a resource of its own.
      #
      # Every model reference is root-anchored: inside Api::V1::Books a bare
      # `Books::Author` resolves to Api::V1::Books::Author and raises NameError.
      #
      # `params[:rank_and_score]` (an ::Api::RankAndScore) lets the index pass the
      # rank and score it already has from the RankedItem row instead of triggering
      # a query per author; show and search omit it and the resource reads the
      # primary author ranking itself. rank and score always come from the same
      # RankedItem. An explicit nil is an error, not a fallback.
      #
      # Show does not embed books (spec D13): an unbounded array is the wrong
      # shape; /api/v1/authors/{slug}/books is where they are.
      class AuthorResource
        include Alba::Resource

        attributes :id, :slug, :name, :sort_name, :birth_year, :death_year

        attribute :rank do |author|
          rank_and_score(author).rank
        end

        attribute :score do |author|
          rank_and_score(author).score
        end

        attribute :image_url do |author|
          file = author.primary_image&.file
          file&.attached? ? Rails.application.routes.url_helpers.rails_public_blob_url(file) : nil
        end

        attribute :url do |author|
          "#{::Api::Host.base_url}/author/#{author.slug}"
        end

        attribute :api_url do |author|
          "#{::Api::Host.base_url}/api/v1/authors/#{author.slug}"
        end

        private

        def rank_and_score(author)
          raise ArgumentError, "pass rank_and_score:, not rank:" if params.key?(:rank)

          params.fetch(:rank_and_score) { ::Api::RankAndScore.of(author.primary_ranked_item) }
        end

        public

        trait :full do
          attributes :alternate_names, :kind

          # The descriptions subsystem, not the legacy books_authors.description
          # column (which the descriptions spec's step D7 drops).
          attribute :description do |author|
            author.primary_description(kind: :summary)&.content
          end
        end
      end
    end
  end
end
