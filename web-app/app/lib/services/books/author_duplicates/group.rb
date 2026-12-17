# frozen_string_literal: true

module Services
  module Books
    module AuthorDuplicates
      # The author records that may be the same person as `author`: those sharing one of its name
      # keys, or a Latin spelling of it (the stored latin_key of either side, or the `latin_key`
      # given for a name not stored yet). Agrees with Snapshot on who shares a name, then drops
      # placeholders and places and keeps at most MAX, those with the most books. Changes nothing.
      class Group
        MAX = 30

        def self.call(author:, latin_key: nil)
          new(author, latin_key).call
        end

        def initialize(author, latin_key)
          @author = author
          @latin_key = latin_key.presence
        end

        def call
          ids = (Snapshot.call([@author.id])[@author.id].author_ids | extra_ids) - [@author.id]
          return [preloaded(@author)] if ids.empty?

          others = ::Books::Author.where(id: ids).includes(:identifiers).to_a
            .select { |other| Services::Books::Authors::AuthorKind.kind(other) == :person }
          [preloaded(@author), *busiest(others)]
        end

        private

        # Records whose name keys or stored latin_key equal the key given for this author, unless the pair was dismissed.
        def extra_ids
          return [] unless @latin_key

          found = ::Books::Author.where("name_keys @> ARRAY[?]::varchar[]", @latin_key).pluck(:id) |
            ::Books::AuthorDuplicateCheck.where(latin_key: @latin_key).pluck(:author_id)
          found - dismissed_ids
        end

        def dismissed_ids
          pairs = ::DuplicateCandidate.not_duplicate.for_type("Books::Author")
          pairs.where(item_a_id: @author.id).pluck(:item_b_id) | pairs.where(item_b_id: @author.id).pluck(:item_a_id)
        end

        def preloaded(author)
          ActiveRecord::Associations::Preloader.new(records: [author], associations: :identifiers).call
          author
        end

        def busiest(others)
          books = ::Books::BookAuthor.where(author_id: others.map(&:id)).group(:author_id).count
          others.sort_by { |other| [-books.fetch(other.id, 0), other.id] }.first(MAX - 1)
        end
      end
    end
  end
end
