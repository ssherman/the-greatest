# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module AuthorDuplicates
      class ImportMatchesTest < ActiveSupport::TestCase
        PREFIX = ::DataImporters::Books::Book::Finder::AUTHOR_LIST_REASON

        setup do
          @book = books_books(:war_and_peace)
        end

        def decision(reason: "#{PREFIX} the Italian title.", outcome: :matched, finder: ::DataImporters::Books::Book::Finder.name,
          created_at: Time.current, record: @book, subject: nil, query: {"title" => "Guerra e pace", "author_names" => ["Leo Tolstoy"], "year" => 1869})
          ::MatchDecision.create!(finder: finder, record: record, subject: subject, outcome: outcome, confidence: :high,
            decided_by: :ai, query: query, reason: reason, created_at: created_at)
        end

        test "lists the matches the author list made, newest first, with what a person needs to judge each" do
          older = decision(created_at: 2.days.ago)
          newer = decision(created_at: 1.day.ago, subject: list_items(:music_albums_item))

          rows = ImportMatches.call

          assert_equal [newer.id, older.id], rows.map { |row| row[:decision_id] }
          row = rows.first
          assert_equal ["Guerra e pace", ["Leo Tolstoy"], 1869], row.values_at(:incoming_title, :incoming_authors, :incoming_year)
          assert_equal [@book.id, "War and Peace", ["Leo Tolstoy"], 1869],
            row.values_at(:book_id, :book_title, :book_authors, :book_year)
          assert_equal ["high", "ListItem##{list_items(:music_albums_item).id}", "#{PREFIX} the Italian title."],
            row.values_at(:confidence, :subject, :reason)
          assert_equal newer.created_at, row[:created_at]
          assert_nil rows.last[:subject]
        end

        test "leaves out other reasons, other finders and unmatched answers" do
          kept = decision
          decision(reason: "Same title and author.")
          decision(finder: "DataImporters::Music::Album::Finder")
          decision(outcome: :unmatched, record: nil)

          assert_equal [kept.id], ImportMatches.call.map { |row| row[:decision_id] }
        end

        test "since and limit bound the list" do
          decision(created_at: 10.days.ago)
          recent = [decision(created_at: 3.days.ago), decision(created_at: 2.days.ago)]

          assert_equal recent.map(&:id).reverse, ImportMatches.call(since: 7.days.ago).map { |row| row[:decision_id] }
          assert_equal [recent.last.id], ImportMatches.call(since: 7.days.ago, limit: 1).map { |row| row[:decision_id] }
        end

        test "a book that no longer exists is shown as gone" do
          gone = decision(record: nil)
          gone.update_columns(record_type: "Books::Book", record_id: 0)

          row = ImportMatches.call.find { |each| each[:decision_id] == gone.id }

          assert_equal [0, "gone", [], nil], row.values_at(:book_id, :book_title, :book_authors, :book_year)
        end

        test "lists only the first authors of the book and needs no query per row" do
          authors = Array.new(5) { |i| ::Books::Author.create!(name: "Co Author #{i}") }
          book = ::Books::Book.create!(title: "Anthology")
          authors.each_with_index { |author, i| ::Books::BookAuthor.create!(book: book, author: author, position: i + 1) }
          3.times { decision(record: book) }

          assert_equal ["Co Author 0", "Co Author 1", "Co Author 2"], ImportMatches.call.first[:book_authors]

          queries = lambda do
            sql = []
            callback = ->(*, payload) { sql << payload[:sql] unless payload[:name] == "SCHEMA" }
            ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { ImportMatches.call }
            sql
          end
          few = queries.call
          3.times { decision(record: book) }
          many = queries.call

          assert_equal few.size, many.size, many.join("\n")
        end
      end
    end
  end
end
