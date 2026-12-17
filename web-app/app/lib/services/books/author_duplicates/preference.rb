# frozen_string_literal: true

module Services
  module Books
    module AuthorDuplicates
      # Which record of a duplicate group to treat as the one the others point at: the best ranked,
      # then the one more people use, then the oldest. Decides nothing about merging; RaisePairs only
      # uses it to pick which pairs to raise.
      module Preference
        module_function

        # Rank, then most lists that people made (auto-generated lists do not count), then lowest id.
        def books(ids)
          ids = ids.uniq
          ranks = ranks_for("Books::Book", ::Books::RankingConfiguration.default_primary, ids)
          lists = ::ListItem.joins(:list).where(listable_type: "Books::Book", listable_id: ids, lists: {auto_generated_kind: nil})
            .group(:listable_id).count
          ids.sort_by { |id| [ranks.fetch(id, Float::INFINITY), -lists.fetch(id, 0), id] }
        end

        # Rank, then most books, then lowest id.
        def authors(ids)
          ids = ids.uniq
          ranks = ranks_for("Books::Author", ::Books::Authors::RankingConfiguration.default_primary, ids)
          books = ::Books::BookAuthor.where(author_id: ids).group(:author_id).count
          ids.sort_by { |id| [ranks.fetch(id, Float::INFINITY), -books.fetch(id, 0), id] }
        end

        def ranks_for(item_type, configuration, ids)
          return {} if configuration.nil?

          ::RankedItem.where(ranking_configuration_id: configuration.id, item_type: item_type, item_id: ids)
            .pluck(:item_id, :rank).to_h.compact
        end
        private_class_method :ranks_for
      end
    end
  end
end
