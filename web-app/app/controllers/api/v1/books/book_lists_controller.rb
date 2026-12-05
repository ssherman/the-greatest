# frozen_string_literal: true

module Api
  module V1
    module Books
      # GET /api/v1/books/:slug/lists -- every active list the book is on
      # GET /api/v1/ranking_configurations/:id/books/:slug/lists -- only the lists that configuration feeds
      #
      # Rows are {position, list}: the book's position on that list and the
      # compact list, whose weight is the primary configuration's or null when
      # the list does not feed it (spec D7). Weighted lists come first; a
      # null-weight row is self-describing, so "100 Notable Books of 2024" is
      # visible from the book's side while /lists/{id} serves it.
      #
      # Every model reference is root-anchored (::Books::…): inside this module
      # a bare Books:: resolves to Api::V1::Books:: and raises NameError.
      class BookListsController < BaseController
        def index
          # Resolved first, so a bad configuration is a 404 before the book.
          configuration = ranking_configuration if nested_configuration_id
          # find_by!(slug:), never friendly.find: 137 books have purely numeric
          # slugs and friendly_id resolves slugs before primary keys.
          book = ::Books::Book.catalog.find_by!(slug: params[:slug])

          render_page(listings_for(book, configuration), path: collection_path("books/#{book.slug}/lists")) do |items|
            counts = item_counts_for(items.map(&:list_id))
            tags = penalty_tags_for(items.map(&:list_id))
            items.map do |item|
              {position: item.position, list: ListResource.new(item.list, params: {weight: item.weight, item_count: counts.fetch(item.list_id, 0), penalty_tags: tags.fetch(item.list_id)}).to_h}
            end
          end
        end

        private

        # Weighted lists first, then by list name (see Books::BookListingsQuery).
        # Under a named configuration only the lists it feeds appear; on the
        # bare route every active list does, weighted on the primary or null.
        def listings_for(book, configuration = nil)
          if configuration
            ::Books::BookListingsQuery.call(book: book, ranking_configuration: configuration, fed_only: true)
          else
            ::Books::BookListingsQuery.call(book: book, ranking_configuration: ::Books::RankingConfiguration.default_primary, fed_only: false)
          end
        end
      end
    end
  end
end
