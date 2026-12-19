# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module AuthorDuplicates
      class IncomingBookTest < ActiveSupport::TestCase
        # Stands in for SameWorkInListTask: records what it was built with and answers as told.
        class FakeTask
          class << self
            attr_accessor :number, :success, :built, :before_answer
          end

          def initialize(**args)
            self.class.built << args
          end

          def call
            self.class.before_answer&.call
            Services::Ai::Result.new(success: self.class.success, ai_chat: :chat,
              data: {number: self.class.number, confidence: "high", reason: "same work"},
              error: (self.class.success ? nil : "boom"))
          end
        end

        setup do
          FakeTask.built = []
          FakeTask.success = true
          FakeTask.number = nil
          FakeTask.before_answer = nil
          @author = ::Books::Author.create!(name: "Jane Quill")
        end

        def book(title, author: @author, **attrs)
          ::Books::Book.create!({title: title}.merge(attrs)).tap do |b|
            ::Books::BookAuthor.create!(book: b, author: author, position: 1)
          end
        end

        def ask(title: "La Signora Dalloway", author_names: ["Jane Quill"], **opts)
          IncomingBook.call(title: title, author_names: author_names, task_class: FakeTask, **opts)
        end

        def fill_books(count)
          now = Time.current
          rows = (1..count).map { |i| {title: format("Filler %03d", i), slug: "filler-#{i}", created_at: now, updated_at: now} }
          ids = ::Books::Book.insert_all!(rows, returning: %w[id]).rows.flatten
          ::Books::BookAuthor.insert_all!(ids.map { |id| {book_id: id, author_id: @author.id, position: 1, created_at: now, updated_at: now} })
        end

        def lines = FakeTask.built.first[:book_lines]

        def assert_not_asked(result)
          assert_equal({asked: false}, result.data)
          assert_predicate result, :success?
          assert_empty FakeTask.built
        end

        test "asks about the books of every author record sharing the name" do
          book("Mrs Dalloway")
          other = ::Books::Author.create!(name: "Jane Quill")
          book("Orlando", author: other)

          ask

          assert_equal 1, FakeTask.built.size
          assert_equal ["Mrs Dalloway", "Orlando"], lines
          assert_equal ["Jane Quill"], FakeTask.built.first[:author_names]
        end

        test "a name key match, not a surname match" do
          dotted = ::Books::Author.create!(name: "J. D. Quill")
          book("Dotted", author: dotted)
          book("Jane's book")

          ask(author_names: ["J. Quill"])
          assert_empty FakeTask.built

          ask(author_names: ["J.D. Quill"])
          assert_equal ["Dotted"], lines
          assert_equal ["J. D. Quill"], FakeTask.built.first[:author_names]
        end

        test "nothing to ask without a title" do
          book("Held")
          assert_not_asked ask(title: " ")
        end

        test "nothing to ask without author names" do
          book("Held")
          assert_not_asked ask(author_names: [])
        end

        test "nothing to ask when no author of ours has the name" do
          assert_not_asked ask(author_names: ["Nobody Atall"])
        end

        test "nothing to ask when the name is only a provisional author" do
          ghost = ::Books::Author.create!(name: "Ghost Writerson", provisional: true)
          book("Held", author: ghost)
          assert_not_asked ask(author_names: ["Ghost Writerson"])
        end

        test "nothing to ask when the name is only a placeholder or place author" do
          ::Books::Country.find_or_create_by!(name: "Chinese")
          unknown = ::Books::Author.create!(name: "Unknown")
          china = ::Books::Author.create!(name: "China")
          book("Held one", author: unknown)
          book("Held two", author: china)

          assert_not_asked ask(author_names: ["Unknown", "China"])
        end

        test "nothing to ask when the author has no books" do
          assert_not_asked ask
        end

        test "nothing to ask when every book is excluded" do
          kept = book("Only one")
          assert_not_asked ask(exclude_ids: [kept.id])
        end

        test "exclude_ids are left out of the list" do
          left = book("Left out")
          book("Kept")

          ask(exclude_ids: [left.id])

          assert_equal ["Kept"], lines
        end

        test "provisional books and books being rebuilt are left out" do
          book("Held")
          book("Provisional", provisional: true)
          rebuilt = book("Rebuilt")
          Services::DuplicateCandidates::BeingRebuilt.stubs(:book_ids).returns(Set[rebuilt.id])

          ask

          assert_equal ["Held"], lines
        end

        test "maps the number back to the book and passes the answer through" do
          book("Zed")
          second = book("Zulu")
          FakeTask.number = 2

          result = ask

          assert_predicate result, :success?
          assert_equal [true, second, "high", "same work", :chat],
            result.data.values_at(:asked, :book, :confidence, :reason, :ai_chat)
        end

        test "no book when the AI named none" do
          book("Held")
          result = ask

          assert_equal [true, nil], [result.data[:asked], result.data[:book]]
        end

        test "a book deleted before the answer is read is no match" do
          doomed = book("Doomed")
          FakeTask.number = 1
          FakeTask.before_answer = -> { doomed.destroy! }

          result = ask

          assert_predicate result, :success?
          assert_nil result.data[:book]
          assert_equal true, result.data[:asked]
        end

        test "a failed call fails" do
          book("Held")
          FakeTask.success = false

          result = ask

          refute_predicate result, :success?
          assert_includes result.errors.join, "boom"
        end

        test "caps the list at 400, ranked books first, and still asks" do
          config = ::Books::RankingConfiguration.default_primary || flunk("no default primary ranking configuration")
          ranked = book("Ranked")
          ::RankedItem.create!(item: ranked, ranking_configuration: config, rank: 1, score: 1.0)
          fill_books(IncomingBook::MAX_BOOKS)

          result = ask

          assert_equal true, result.data[:asked]
          assert_equal IncomingBook::MAX_BOOKS, lines.size
          assert_match(/\ARanked/, lines.first)
        end

        test "the cap is applied after exclude_ids are removed" do
          config = ::Books::RankingConfiguration.default_primary || flunk("no default primary ranking configuration")
          ranked = book("Ranked")
          ::RankedItem.create!(item: ranked, ranking_configuration: config, rank: 1, score: 1.0)
          fill_books(IncomingBook::MAX_BOOKS)

          ask(exclude_ids: [ranked.id])

          assert_equal IncomingBook::MAX_BOOKS, lines.size
          assert lines.none? { |line| line.start_with?("Ranked") }
        end

        test "uses at most 30 author records, those with the most books" do
          authors = Array.new(IncomingBook::MAX_AUTHORS + 1) { ::Books::Author.create!(name: "Jane Quill") }
          small = authors.pop
          authors.each_with_index { |author, i| 2.times { |n| book("Big #{i} #{n}", author: author) } }
          book("Small only", author: small)

          ask

          assert_equal IncomingBook::MAX_AUTHORS * 2, lines.size
          refute_includes lines, "Small only"
        end

        test "the incoming line is title and subtitle joined, then the year when given" do
          book("Held")

          ask(title: "Lighthouse", subtitle: "A Novel", year: 1927)
          ask(title: "Plain")

          assert_equal ["Lighthouse: A Novel | 1927", "Plain"], FakeTask.built.map { |args| args[:incoming] }
        end
      end
    end
  end
end
