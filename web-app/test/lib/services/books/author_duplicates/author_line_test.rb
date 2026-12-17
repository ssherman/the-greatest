# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module AuthorDuplicates
      class AuthorLineTest < ActiveSupport::TestCase
        test "names, also-known-as, life dates, titles and identifiers appear" do
          author = ::Books::Author.create!(name: "Sarah Weinman", alternate_names: ["S. Weinman"], birth_year: 1900, death_year: 1980)
          book = ::Books::Book.create!(title: "The Real Lolita")
          ::Books::BookAuthor.create!(book: book, author: author, position: 1)
          author.identifiers.create!(identifier_type: :books_author_wikidata_qid, value: "Q123")

          line = AuthorLine.call(author.reload)

          assert_includes line, "Sarah Weinman"
          assert_includes line, "also known as S. Weinman"
          assert_includes line, "1900"
          assert_includes line, "1980"
          assert_includes line, "The Real Lolita"
          assert_includes line, "ids: wikidata_qid Q123"
        end

        test "a kind other than person is named" do
          assert_includes AuthorLine.call(::Books::Author.create!(name: "Pen Co", kind: :organization)), "kind: organization"
        end
      end
    end
  end
end
