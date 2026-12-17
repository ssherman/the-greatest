# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module AuthorDuplicates
      class CheckAuthorTest < ActiveSupport::TestCase
        # Builds a stand-in for an AI task class. `answer` is called with the task's arguments and
        # returns the Services::Ai::Result; every call is recorded in `calls`.
        def fake_task(keys, &answer)
          calls = []
          klass = Class.new do
            define_method(:initialize) { |**args| @args = args }
            define_method(:call) do
              calls << @args
              answer.call(@args)
            end
          end
          klass.define_singleton_method(:calls) { calls }
          klass
        end

        def ok(data, chat = nil) = Services::Ai::Result.new(success: true, data: data, ai_chat: chat)

        def failure = Services::Ai::Result.new(success: false, error: "boom")

        def latin(name = "Sarah Weinman") = fake_task([:author_name]) { ok({name: name}) }

        def authors(groups = []) = fake_task([:author_lines]) { ok({groups: groups, reasoning: "same person"}, ai_chats(:ranking_chat)) }

        # Calls every book the same work.
        def books(groups = [{members: [1, 2], confidence: "high", reason: "same"}], &block)
          fake_task([:book_lines]) { |args| block ? block.call(args) : ok({groups: groups}, ai_chats(:general_chat)) }
        end

        def author(name = "Jane Quill", books: 2, **attrs)
          ::Books::Author.create!(name: name, **attrs).tap { |a| books.times { |n| book_for(a, "#{name} #{n}") } }
        end

        def book_for(author, title)
          ::Books::Book.create!(title: title).tap { |b| ::Books::BookAuthor.create!(book: b, author: author, position: 1) }
        end

        def check(author, latin_task: latin, authors_task: authors, books_task: books)
          CheckAuthor.call(author: author, latin_task: latin_task, authors_task: authors_task, books_task: books_task)
        end

        def gone(author)
          ::Books::BookAuthor.where(author_id: author.id).delete_all
          ::Books::Author.where(id: author.id).delete_all
        end

        def row(author) = ::Books::AuthorDuplicateCheck.find_by(author_id: author.id)

        def due?(author) = DueAuthors.ids(limit: 100_000).include?(author.id)

        def author_pairs(*authors) = DuplicateCandidate.where(item_type: "Books::Author", item_a_id: authors.map(&:id)).count

        test "raises the pairs and records what it saw" do
          jane = author

          result = check(jane)

          assert_equal [true, :compared, 1], [result.success?, result.data[:outcome], result.data[:pairs_raised]]
          assert_equal 1, DuplicateCandidate.where(item_type: "Books::Book", item_a_id: jane.books.pluck(:id)).count
          saved = row(jane)
          seen = Snapshot.call([jane.id])[jane.id]
          assert_equal [seen.book_keys.sort, seen.author_ids], [saved.seen_book_keys.sort, saved.seen_author_ids]
          assert_equal [2, 1, ai_chats(:general_chat)], [saved.books_count, saved.pairs_raised, saved.ai_chat]
          assert_equal [], saved.low_confidence
          assert_not_nil saved.checked_at
          refute due?(jane)
        end

        test "a placeholder author makes no AI call and stops being due" do
          unknown = author("Unknown")
          tasks = {latin_task: latin, authors_task: authors, books_task: books}

          result = check(unknown, **tasks)

          assert_equal :not_a_person, result.data[:outcome]
          assert_empty tasks.values.flat_map(&:calls)
          assert_not_nil row(unknown).checked_at
          refute due?(unknown)
        end

        test "a lone author record with fewer than two books makes no AI call and stops being due" do
          lone = author(books: 1)
          authors_task = authors
          books_task = books

          result = check(lone, authors_task: authors_task, books_task: books_task)

          assert_equal :nothing_to_compare, result.data[:outcome]
          assert_empty authors_task.calls + books_task.calls
          assert_not_nil row(lone).checked_at
        end

        test "two records the AI calls one person: an author pair, both lists compared, both rows seen" do
          first = author("Jane Quill", books: 1)
          second = author("Jane Quill", books: 1)
          books_task = books
          group = [{members: [1, 2], confidence: "high"}]

          result = check(first, authors_task: authors(group), books_task: books_task)

          assert_equal 2, books_task.calls.first[:book_lines].size
          assert_equal 1, author_pairs(first, second)
          assert_equal 2, result.data[:pairs_raised]
          assert_not_nil row(first).checked_at
          assert_not_nil row(second).checked_at
        end

        test "a record the AI did not confirm is not marked seen and stays due" do
          jane = author("Jane Quill", books: 2)
          other = author("Jane Quill", books: 3)
          books_task = books

          check(jane, authors_task: authors([]), books_task: books_task)

          assert_equal 2, books_task.calls.first[:book_lines].size
          assert_nil row(other)&.checked_at
          assert_includes DueAuthors.ids(limit: 1000), other.id
        end

        test "a record the AI is unsure about is not marked seen and stays due" do
          jane = author("Jane Quill", books: 2)
          other = author("Jane Quill", books: 3)

          check(jane, authors_task: authors([{members: [1, 2], confidence: "low"}]))

          assert_nil row(other)&.checked_at
          assert_includes DueAuthors.ids(limit: 1000), other.id
        end

        test "two other records grouped together are raised as a pair but not marked seen" do
          jane = author("Jane Quill", books: 3)
          second = author("Jane Quill", books: 1)
          third = author("Jane Quill", books: 1)
          members = [second, third].map { |a| Services::Books::AuthorDuplicates::Group.call(author: jane).index(a) + 1 }

          check(jane, authors_task: authors([{members: members, confidence: "high"}]))

          assert_equal 1, author_pairs(second, third)
          assert_nil row(second)&.checked_at
          assert_nil row(third)&.checked_at
          assert_not_nil row(jane).checked_at
        end

        test "a confirmed record merged away during the AI call is skipped" do
          first = author("Jane Quill", books: 1)
          second = author("Jane Quill", books: 1)
          destroying = books { |_| gone(second) && ok({groups: []}) }

          result = check(first, authors_task: authors([{members: [1, 2], confidence: "high"}]), books_task: destroying)

          assert result.success?
          assert_not_nil row(first).checked_at
          assert_nil row(second)
        end

        test "the author itself destroyed during the AI call raises nothing and leaves no row" do
          jane = author("Jane Quill", books: 2)
          destroying = books { |_| gone(jane) && ok({groups: []}) }

          assert check(jane, books_task: destroying).success?
          assert_nil row(jane)
        end

        test "low confidence groups of books and authors are kept on the row, and raise nothing" do
          first = author("Jane Quill", books: 2)
          second = author("Jane Quill", books: 1)
          unsure = books([{members: [1, 2], confidence: "low", reason: "maybe"}])

          check(first, authors_task: authors([{members: [1, 2], confidence: "low"}]), books_task: unsure)

          stored = row(first).low_confidence
          assert_equal %w[Books::Author Books::Book], stored.map { |l| l["item_type"] }.sort
          assert_equal [[first.id, second.id].sort], stored.select { |l| l["item_type"] == "Books::Author" }.map { |l| l["ids"] }
          assert_equal 0, author_pairs(first, second)
          assert_equal 0, DuplicateCandidate.where(item_type: "Books::Book", item_a_id: first.books.pluck(:id)).count
        end

        test "medium counts as the same person" do
          first = author("Jane Quill", books: 1)
          second = author("Jane Quill", books: 1)

          check(first, authors_task: authors([{members: [1, 2], confidence: "medium"}]))

          assert_equal 1, author_pairs(first, second)
        end

        test "low does not: no author pair and only this author's books" do
          first = author("Jane Quill", books: 2)
          second = author("Jane Quill", books: 3)
          books_task = books

          check(first, authors_task: authors([{members: [1, 2], confidence: "low"}]), books_task: books_task)

          assert_equal 0, author_pairs(first, second)
          assert_equal 2, books_task.calls.first[:book_lines].size
        end

        test "another confirmed record stays due when it shares a name with someone this check did not ask about" do
          first = author("Jane Quill", books: 1)
          second = author("Jane Quill", books: 1)
          author("Unknown", books: 0, alternate_names: ["Jane Quill"])

          check(first, authors_task: authors([{members: [1, 2], confidence: "high"}]))

          assert_not_nil row(first).checked_at
          assert_nil row(second)&.checked_at
        end

        test "another confirmed record whose Latin spelling was never asked stays due" do
          first = author("Jane Quill", books: 1, alternate_names: ["Сара Вайнман"])
          second = author("Сара Вайнман", books: 1)

          check(first, authors_task: authors([{members: [1, 2], confidence: "high"}]))

          assert_nil row(second)&.checked_at
        end

        test "a name in another alphabet is asked for once, even when the answer was nil" do
          russian = author("Сара Вайнман")
          latin_task = latin("Sarah Weinman")

          check(russian, latin_task: latin_task)

          assert_equal Services::Text::PersonNameKey.call("Sarah Weinman"), row(russian).latin_key
          assert_not_nil row(russian).latin_asked_at
          assert_equal "Сара Вайнман", latin_task.calls.first[:author_name]

          nil_task = fake_task([:author_name]) { ok({name: nil}) }
          other = author("Иван Иванов")
          check(other, latin_task: nil_task)
          check(other, latin_task: nil_task)
          assert_equal 1, nil_task.calls.size
          assert_nil row(other).latin_key
        end

        test "a failed Latin call leaves latin_asked_at nil" do
          russian = author("Сара Вайнман")

          result = check(russian, latin_task: fake_task([:author_name]) { failure })

          refute result.success?
          assert_nil row(russian).latin_asked_at
        end

        test "a common name over the cap does not stay due" do
          jane = author("Common Name", books: 2)
          39.times { |n| author("Common Name", books: 1) }

          check(jane, authors_task: authors, books_task: books([]))

          assert_equal 39, row(jane).seen_author_ids.size
          refute due?(jane)
        end

        {
          "the Latin" => [:latin_task, ->(t) { t.fake_task([:author_name]) { t.failure } }, "Сара Вайнман"],
          "the authors" => [:authors_task, ->(t) { t.fake_task([:author_lines]) { t.failure } }, "Jane Quill"],
          "the books" => [:books_task, ->(t) { t.fake_task([:book_lines]) { t.failure } }, "Jane Quill"]
        }.each do |label, (key, builder, name)|
          test "a failed AI call (#{label} task) raises no book pairs and leaves the author due" do
            jane = author(name)
            author(name, books: 1) if key == :authors_task
            before = DueAuthors.count

            result = check(jane, key => builder.call(self))

            refute result.success?
            assert_not_nil row(jane).attempted_at
            assert_nil row(jane).checked_at
            assert_equal before, DueAuthors.count
            assert_equal 0, DuplicateCandidate.where(item_type: "Books::Book", item_a_id: jane.books.pluck(:id)).count
          end
        end

        test "a check that succeeds clears attempted_at" do
          jane = author
          ::Books::AuthorDuplicateCheck.create!(author: jane, attempted_at: 1.hour.ago)

          check(jane)

          assert_nil row(jane).attempted_at
        end

        test "a book added during the AI call leaves the author due" do
          jane = author
          adding = books { |_| book_for(jane, "Arrived Late") && ok({groups: []}) }

          check(jane, books_task: adding)

          assert due?(jane)
        end

        test "a book shared by two authors gives one pair after both are checked" do
          first = author("Jane Quill", books: 0)
          second = author("Jane Quill", books: 0)
          [first, second].each { |a| %w[Shared Twin].each { |t| ::Books::BookAuthor.create!(book: ::Books::Book.find_or_create_by!(title: t), author: a, position: 1) } }
          ids = ::Books::Book.where(title: %w[Shared Twin]).pluck(:id)

          check(first)
          check(second, authors_task: authors)

          assert_equal 1, DuplicateCandidate.where(item_type: "Books::Book", item_a_id: ids).count
        end
      end
    end
  end
end
