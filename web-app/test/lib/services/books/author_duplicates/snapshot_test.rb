# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module AuthorDuplicates
      class SnapshotTest < ActiveSupport::TestCase
        def author(name, alternate_names: [])
          ::Books::Author.create!(name: name, alternate_names: alternate_names)
        end

        def book_for(author, title, **attrs)
          ::Books::Book.create!(title: title, **attrs).tap do |book|
            ::Books::BookAuthor.create!(book: book, author: author, position: 1)
          end
        end

        def keys_of(author) = Snapshot.call([author.id])[author.id].book_keys

        test "a key per title, subtitle and alternate title of each book" do
          jane = author("Jane Quill")
          book = book_for(jane, "Night Garden", subtitle: "A Novel", alternate_titles: ["Le Jardin", "Der Garten"])

          keys = keys_of(jane)
          assert_equal 4, keys.size

          book.update_columns(title: "NIGHT GARDEN")
          assert_equal keys.sort, keys_of(jane).sort

          book.update_columns(title: "Night Orchard")
          assert_equal 3, (keys & keys_of(jane)).size
          assert_equal 4, keys_of(jane).size
        end

        test "leaves out provisional books and books being rebuilt" do
          jane = author("Jane Quill")
          book_for(jane, "Kept")
          book_for(jane, "Draft", provisional: true)
          rebuilt = book_for(jane, "Rebuilt")
          Services::DuplicateCandidates::BeingRebuilt.stubs(:book_ids_relation).returns(::Books::Book.where(id: rebuilt.id).select(:id))

          assert_equal 1, keys_of(jane).size
        end

        test "an author with nothing gets empty arrays" do
          jane = author("Jane Quill")

          seen = Snapshot.call([jane.id])[jane.id]

          assert_equal [[], []], [seen.book_keys, seen.author_ids]
          assert_equal({}, Snapshot.call([]))
        end

        test "author_ids are the other records sharing a name key or a stored latin_key, without dismissed pairs" do
          jane = author("Jane Quill")
          other = author("J. Quill", alternate_names: ["Jane Quill"])
          latin = author("Жан Квилл")
          ::Books::AuthorDuplicateCheck.create!(author: latin, latin_key: "jane quill")
          stranger = author("Someone Else")

          assert_equal [other.id, latin.id].sort, Snapshot.call([jane.id])[jane.id].author_ids.sort
          assert_equal [jane.id, latin.id].sort, Snapshot.call([other.id])[other.id].author_ids.sort
          assert_equal [jane.id, other.id].sort, Snapshot.call([latin.id])[latin.id].author_ids.sort
          assert_empty Snapshot.call([stranger.id])[stranger.id].author_ids

          a, b = [jane.id, other.id].sort
          DuplicateCandidate.create!(item_type: "Books::Author", item_a_id: a, item_b_id: b, source: :author_check, status: :not_duplicate)

          assert_equal [latin.id], Snapshot.call([jane.id])[jane.id].author_ids
          assert_equal [latin.id], Snapshot.call([other.id])[other.id].author_ids
        end
      end
    end
  end
end
