# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module AuthorDuplicates
      class DueAuthorsTest < ActiveSupport::TestCase
        def author(name, alternate_names: [])
          ::Books::Author.create!(name: name, alternate_names: alternate_names)
        end

        def book_for(author, title, **attrs)
          ::Books::Book.create!(title: title, **attrs).tap do |book|
            ::Books::BookAuthor.create!(book: book, author: author, position: 1)
          end
        end

        def mark_seen(author, **attrs)
          seen = Snapshot.call([author.id])[author.id]
          ::Books::AuthorDuplicateCheck.find_or_initialize_by(author_id: author.id).tap do |row|
            row.update!(seen_book_keys: seen.book_keys, seen_author_ids: seen.author_ids, checked_at: Time.current, **attrs)
          end
        end

        def due?(author) = DueAuthors.ids(limit: 100_000).include?(author.id)

        test "two books and no row is due; one book and no row is not" do
          two = author("Jane Quill")
          book_for(two, "One")
          book_for(two, "Two")
          one = author("Carl Dunne")
          book_for(one, "Only")

          assert due?(two)
          refute due?(one)
        end

        test "a being-rebuilt verdict with no book id does not hide every book" do
          jane = author("Jane Quill")
          book_for(jane, "One")
          book_for(jane, "Two")
          verdict = ::Books::RepairVerdict.new(kind: :reimport_mixed, subject_key: "reimport:mixed:none", payload: {"title" => "x"}, decided_by: :rule, status: :approved)
          verdict.save!(validate: false)
          verdict.update_columns(payload: {"title" => "x"})
          assert_equal 1, Services::DuplicateCandidates::BeingRebuilt.book_ids_relation.to_a.size

          assert due?(jane)
        end

        test "two records of one name with one book each are both due" do
          a = author("Jane Quill")
          b = author("Jane Quill")
          book_for(a, "One")
          book_for(b, "Two")

          assert due?(a)
          assert due?(b)
        end

        test "a name with no Latin letter is due with a single book" do
          non_latin = author("Жан Квилл")
          book_for(non_latin, "Одна")

          assert due?(non_latin)
        end

        test "once seen, not due" do
          jane = author("Jane Quill")
          book_for(jane, "One")
          book_for(jane, "Two")
          mark_seen(jane)

          refute due?(jane)
        end

        test "a new book, a new title or a new alternate title makes it due, even written past the callbacks" do
          jane = author("Jane Quill")
          first = book_for(jane, "One")
          book_for(jane, "Two")
          mark_seen(jane)
          refute due?(jane)

          new_book = ::Books::Book.insert_all!([{title: "Three", slug: "three-#{SecureRandom.hex(3)}", created_at: Time.current, updated_at: Time.current}], returning: %w[id]).first["id"]
          ::Books::BookAuthor.insert_all!([{book_id: new_book, author_id: jane.id, position: 1, created_at: Time.current, updated_at: Time.current}])
          assert due?(jane)

          mark_seen(jane)
          refute due?(jane)
          first.update_columns(title: "One, Revised")
          assert due?(jane)

          mark_seen(jane)
          refute due?(jane)
          first.update_columns(alternate_titles: ["Uno"])
          assert due?(jane)
        end

        test "losing a book does not" do
          jane = author("Jane Quill")
          book_for(jane, "One")
          lost = book_for(jane, "Two")
          mark_seen(jane)

          ::Books::BookAuthor.where(book_id: lost.id).delete_all

          refute due?(jane)
        end

        test "a new record sharing the name does" do
          jane = author("Jane Quill")
          book_for(jane, "One")
          book_for(jane, "Two")
          mark_seen(jane)
          refute due?(jane)

          author("Jane Quill")

          assert due?(jane)
        end

        test "a provisional book does not; promoting it does" do
          jane = author("Jane Quill")
          book_for(jane, "One")
          book_for(jane, "Two")
          draft = book_for(jane, "Draft", provisional: true)
          mark_seen(jane)

          refute due?(jane)

          draft.update_columns(provisional: false)

          assert due?(jane)
        end

        test "ranked authors by rank first, then authors with a ranked book, then most books" do
          author_config = ::Books::Authors::RankingConfiguration.default_primary
          book_config = ::Books::RankingConfiguration.default_primary
          best = author("Aaa Best")
          second = author("Bbb Second")
          with_ranked_book = author("Ccc Ranked Book")
          many = author("Ddd Many")
          few = author("Eee Few")
          [best, second, with_ranked_book, many, few].each { |a| 2.times { |i| book_for(a, "#{a.name} #{i}") } }
          book_for(many, "Extra")
          RankedItem.create!(item: best, ranking_configuration: author_config, rank: 5)
          RankedItem.create!(item: second, ranking_configuration: author_config, rank: 9)
          RankedItem.create!(item: with_ranked_book.books.first, ranking_configuration: book_config, rank: 1)

          ids = DueAuthors.ids(limit: 100_000)
          order = [best, second, with_ranked_book, many, few].map { |a| ids.index(a.id) }

          assert_equal order.sort, order
          refute_includes order, nil
        end

        test "limit and count" do
          before = DueAuthors.count
          3.times do |i|
            a = author("Dup Name #{i}")
            book_for(a, "A #{i}")
            book_for(a, "B #{i}")
          end

          assert_equal before + 3, DueAuthors.count
          assert_equal 2, DueAuthors.ids(limit: 2).size
        end

        test "an author attempted an hour ago and not finished is counted but not handed out; one attempted 7 hours ago is" do
          recent = author("Jane Quill")
          stale = author("Carl Dunne")
          [recent, stale].each do |a|
            book_for(a, "One #{a.name}")
            book_for(a, "Two #{a.name}")
          end
          ::Books::AuthorDuplicateCheck.create!(author: recent, attempted_at: 1.hour.ago)
          ::Books::AuthorDuplicateCheck.create!(author: stale, attempted_at: 7.hours.ago)
          ids = DueAuthors.ids(limit: 100_000)

          refute_includes ids, recent.id
          assert_includes ids, stale.id
          assert_operator DueAuthors.count, :>=, ids.size + 1
        end
      end
    end
  end
end
