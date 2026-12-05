# frozen_string_literal: true

module Services
  module Books
    module Covers
      # Copies one of a book's own edition images onto the book as its cover, for
      # a book that has none worth keeping. Editions are tried in binding order
      # (hardcover first), lowest popularity first within a binding, nil last,
      # for as long as the book has no cover or one that can still be upgraded
      # (a 120px hardcover image does not stop the walk before a 400px paperback
      # one), whatever each attempt returned. Reports :applied if any attempt did.
      class EditionCover
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        def self.call(**)
          new(**).call
        end

        def initialize(book:)
          @book = book
        end

        def call
          attempts = []
          image = nil
          outcome = :nothing_to_apply

          candidates.each do |edition, edition_image|
            result = Attach.call(target: @book, source: "edition", from_image: edition_image, metadata: {"source_edition_id" => edition.id})
            attempts << {edition_id: edition.id, binding: edition.book_binding, outcome: result.data[:outcome], reason: result.data[:reason]}
            if result.data[:outcome] == :applied
              image = result.data[:image]
              outcome = :applied
            elsif outcome != :applied
              outcome = result.data[:outcome]
            end
            cover = current_cover
            break unless cover.nil? || Rules.upgradeable?(cover)
          end

          Result.new(success?: true, errors: [], data: {outcome: outcome, attempts: attempts, image: image})
        end

        private

        def current_cover = @book.images.primary.order(:id).last

        def candidates
          rank = Rules::BINDING_ORDER.each_with_index.to_h
          pairs = @book.editions.includes(:primary_image).filter_map do |edition|
            image = edition.primary_image
            [edition, image] if image&.file&.attached?
          end
          pairs.sort_by do |edition, _|
            [rank.fetch(edition.book_binding.to_s, rank.size), edition.popularity.nil? ? 1 : 0, edition.popularity.to_i, edition.id]
          end
        end
      end
    end
  end
end
