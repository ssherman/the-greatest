# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module AuthorDuplicates
      class PreferenceTest < ActiveSupport::TestCase
        def author(name) = ::Books::Author.create!(name: name)

        def book(title) = ::Books::Book.create!(title: title)

        test "books: rank first, then most hand-made lists, then lowest id" do
          ranked, listed, older, newer = %w[R L O N].map { |t| book(t) }
          config = ::Books::RankingConfiguration.default_primary
          RankedItem.create!(item: ranked, ranking_configuration: config, rank: 3)
          2.times { |n| ::Books::List.create!(name: "L#{n}").list_items.create!(listable: listed, position: 1) }
          auto = ::Books::List.create!(name: "Auto")
          auto.list_items.create!(listable: newer, position: 1)
          auto.update_column(:auto_generated_kind, ::List.auto_generated_kinds.fetch("user_favorites"))

          assert_equal [ranked.id, listed.id, older.id, newer.id], Preference.books([newer.id, older.id, listed.id, ranked.id])
        end

        test "authors: rank first, then most books, then lowest id" do
          ranked, busy, older, newer = %w[A B C D].map { |n| author(n) }
          RankedItem.create!(item: ranked, ranking_configuration: ::Books::Authors::RankingConfiguration.default_primary, rank: 2)
          2.times { |n| ::Books::BookAuthor.create!(book: book("B#{n}"), author: busy, position: 1) }

          assert_equal [ranked.id, busy.id, older.id, newer.id], Preference.authors([newer.id, older.id, busy.id, ranked.id])
        end
      end
    end
  end
end
