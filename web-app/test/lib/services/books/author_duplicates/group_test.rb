# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module AuthorDuplicates
      class GroupTest < ActiveSupport::TestCase
        def author(name, alternate_names: [])
          ::Books::Author.create!(name: name, alternate_names: alternate_names)
        end

        def with_books(author, count)
          count.times do |n|
            book = ::Books::Book.create!(title: "#{author.name} #{n}")
            ::Books::BookAuthor.create!(book: book, author: author, position: 1)
          end
        end

        test "records sharing a name or alternate name join, the author first" do
          jane = author("Jane Quill")
          same = author("Jane Quill")
          alternate = author("J. Quill", alternate_names: ["Jane Quill"])
          author("Someone Else")

          group = Group.call(author: jane)

          assert_equal jane, group.first
          assert_equal [same.id, alternate.id].sort, group.drop(1).map(&:id).sort
        end

        test "identifiers are preloaded" do
          jane = author("Jane Quill")
          author("Jane Quill")

          assert Group.call(author: jane).all? { |a| a.association(:identifiers).loaded? }
        end

        test "a stored latin key joins in both directions" do
          russian = author("Сара Вайнман")
          latin = author("Sarah Weinman")
          ::Books::AuthorDuplicateCheck.create!(author: russian, latin_key: "sarah weinman")

          assert_equal [russian, latin], Group.call(author: russian)
          assert_equal [latin, russian], Group.call(author: latin)
        end

        test "a dismissed pair joined only by a latin key stays apart in both directions" do
          russian = author("Сара Вайнман")
          latin = author("Sarah Weinman")
          ::Books::AuthorDuplicateCheck.create!(author: russian, latin_key: "sarah weinman")
          ::DuplicateCandidate.create!(item_type: "Books::Author", item_a_id: [russian.id, latin.id].min, item_b_id: [russian.id, latin.id].max,
            status: :not_duplicate, source: :author_check)

          assert_equal [russian], Group.call(author: russian)
          assert_equal [latin], Group.call(author: latin)
        end

        test "placeholders, places and dismissed pairs never join" do
          ::Books::Country.find_or_create_by!(name: "Chinese")
          unknown = author("Unknown")
          author("Unknown")
          china = author("China")
          author("China")
          jane = author("Jane Quill")
          twin = author("Jane Quill")
          ::DuplicateCandidate.create!(item_type: "Books::Author", item_a_id: [jane.id, twin.id].min, item_b_id: [jane.id, twin.id].max,
            status: :not_duplicate, source: :author_check)

          assert_equal [unknown], Group.call(author: unknown)
          assert_equal [china], Group.call(author: china)
          assert_equal [jane], Group.call(author: jane)
        end

        test "a provisional namesake is not in the group, and does not keep the author due" do
          jane = author("Jane Quill")
          draft = author("Jane Quill")
          draft.update_columns(provisional: true)

          assert_equal [jane], Group.call(author: jane)
          assert_equal [draft.id], Snapshot.call([jane.id])[jane.id].author_ids
        end

        test "a common name is capped at 30, keeping the records with the most books" do
          first = author("Jane Quill")
          others = Array.new(34) { author("Jane Quill") }
          busy = others.last(3)
          busy.each { |a| with_books(a, 2) }

          group = Group.call(author: first)

          assert_equal Group::MAX, group.size
          assert_equal first, group.first
          assert_empty busy - group
        end
      end
    end
  end
end
