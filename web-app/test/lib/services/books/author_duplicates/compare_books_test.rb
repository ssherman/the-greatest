# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module AuthorDuplicates
      class CompareBooksTest < ActiveSupport::TestCase
        # Stands in for GroupSameBooksTask: records every call, answers per call index.
        class FakeTask
          class << self
            attr_accessor :answers, :calls, :chat
          end

          def initialize(author_names:, book_lines:, hint_lines:, focus: nil, parent: nil)
            self.class.calls << {author_names: author_names, book_lines: book_lines, hint_lines: hint_lines, focus: focus, parent: parent}
            @index = self.class.calls.size - 1
          end

          def call
            answer = self.class.answers[@index] || {groups: []}
            return Services::Ai::Result.new(success: false, error: "boom") if answer == :fail

            Services::Ai::Result.new(success: true, data: answer, ai_chat: self.class.chat)
          end
        end

        setup do
          FakeTask.calls = []
          FakeTask.answers = []
          FakeTask.chat = nil
        end

        def entries(count)
          (1..count).map do |n|
            BookList::Entry.new(id: 1000 + n, title: "Title #{n}", subtitle: nil, alternate_titles: [], year: nil, collection: false, ranked: false)
          end
        end

        def hints(**given) = Hints.new(title: [], isbn: [], goodreads_work: [], **given)

        def compare(count, hints: self.hints)
          CompareBooks.call(author_names: ["Woolf"], entries: entries(count), hints: hints, task_class: FakeTask)
        end

        test "one call, with no focus, for 100 books" do
          compare(100)

          assert_equal 1, FakeTask.calls.size
          assert_nil FakeTask.calls.first[:focus]
          assert_equal 100, FakeTask.calls.first[:book_lines].size
        end

        test "250 books make three calls, each holding every line, focused 1..100, 101..200 and 201..250" do
          compare(250)

          assert_equal [1..100, 101..200, 201..250], FakeTask.calls.map { |c| c[:focus] }
          assert_equal [250, 250, 250], FakeTask.calls.map { |c| c[:book_lines].size }
        end

        test "every call holds all the hints" do
          result = compare(250, hints: hints(isbn: [[1001, 1250]]))

          assert result.success?
          assert_equal [["Same ISBN or ASIN: 1, 250"]] * 3, FakeTask.calls.map { |c| c[:hint_lines] }
        end

        test "book lines say what we know of each book" do
          list = [BookList::Entry.new(id: 7, title: "To the Lighthouse", subtitle: "A Novel", alternate_titles: ["Al faro", "Vers le phare"],
            year: 1927, collection: true, ranked: true), BookList::Entry.new(id: 8, title: "Orlando", subtitle: nil, alternate_titles: [], year: nil, collection: false, ranked: false)]

          CompareBooks.call(author_names: ["Woolf"], entries: list, hints: hints, task_class: FakeTask)

          assert_equal ["To the Lighthouse: A Novel | also: Al faro; Vers le phare | 1927 | collection | ranked", "Orlando"], FakeTask.calls.first[:book_lines]
        end

        test "at most ten alternate titles are shown" do
          list = [BookList::Entry.new(id: 7, title: "T", subtitle: nil, alternate_titles: (1..12).map { |n| "alt#{n}" }, year: nil, collection: false, ranked: false)]

          CompareBooks.call(author_names: ["Woolf"], entries: list, hints: hints, task_class: FakeTask)

          assert_includes FakeTask.calls.first[:book_lines].first, "alt10"
          refute_includes FakeTask.calls.first[:book_lines].first, "alt11"
        end

        test "hint lines use the numbers of the list, one line per kind" do
          compare(5, hints: hints(title: [[1001, 1003]], goodreads_work: [[1002, 1004, 1005]]))

          assert_equal ["Same title: 1, 3", "Same Goodreads work: 2, 4, 5"], FakeTask.calls.first[:hint_lines]
        end

        test "numbers map back to the ids" do
          FakeTask.answers = [{groups: [{members: [2, 4], confidence: "high", reason: "Orlando"}]}]

          result = compare(5)

          assert_equal [{ids: [1002, 1004], confidence: "high", reason: "Orlando"}], result.data[:groups]
        end

        test "groups from different calls that overlap become one, at the lower confidence, with the first reason" do
          FakeTask.answers = [
            {groups: [{members: [1, 2], confidence: "high", reason: "first"}]},
            {groups: [{members: [2, 150], confidence: "medium", reason: "second"}]},
            {groups: []}
          ]

          result = compare(250)

          assert_equal [{ids: [1001, 1002, 1150], confidence: "medium", reason: "first"}], result.data[:groups]
        end

        test "the lower confidence wins whichever call said it" do
          FakeTask.answers = [
            {groups: [{members: [1, 2], confidence: "medium", reason: "first"}]},
            {groups: [{members: [2, 150], confidence: "high", reason: "second"}]},
            {groups: []}
          ]

          assert_equal [{ids: [1001, 1002, 1150], confidence: "medium", reason: "first"}], compare(250).data[:groups]
        end

        test "the merged reason is the first reported, whatever the merge history, in order of first appearance" do
          FakeTask.answers = [{groups: [
            {members: [1, 2], confidence: "high", reason: "a"}, {members: [5, 6], confidence: "high", reason: "b"},
            {members: [2, 9], confidence: "high", reason: "c"}, {members: [6, 9], confidence: "high", reason: "d"}
          ]}]

          result = compare(10)

          assert_equal [{ids: [1001, 1002, 1005, 1006, 1009], confidence: "high", reason: "a"}], result.data[:groups]
        end

        test "a separate group keeps its place when later groups merge into an earlier one" do
          FakeTask.answers = [{groups: [
            {members: [1, 2], confidence: "high", reason: "a"}, {members: [5, 6], confidence: "high", reason: "b"},
            {members: [2, 3], confidence: "high", reason: "c"}
          ]}]

          assert_equal %w[a b], compare(10).data[:groups].map { |g| g[:reason] }
        end

        test "a low group reported by two calls is returned once" do
          FakeTask.answers = [
            {groups: [{members: [50, 150], confidence: "low", reason: "guess"}]},
            {groups: [{members: [150, 50], confidence: "low", reason: "guess again"}]},
            {groups: []}
          ]

          assert_equal [{ids: [1050, 1150], reason: "guess"}], compare(250).data[:low]
        end

        test "a hint with fewer than two books in the list gives no line" do
          compare(5, hints: hints(isbn: [[1001, 9999]], title: [[1002, 1003]]))

          assert_equal ["Same title: 2, 3"], FakeTask.calls.first[:hint_lines]
        end

        test "groups that do not overlap stay apart" do
          FakeTask.answers = [{groups: [{members: [1, 2], confidence: "high", reason: "a"}, {members: [3, 4], confidence: "medium", reason: "b"}]}]

          assert_equal 2, compare(5).data[:groups].size
        end

        test "low groups are returned apart and not merged into the others" do
          FakeTask.answers = [{groups: [{members: [1, 2], confidence: "high", reason: "sure"}, {members: [2, 3], confidence: "low", reason: "guess"}]}]

          result = compare(5)

          assert_equal [{ids: [1001, 1002], confidence: "high", reason: "sure"}], result.data[:groups]
          assert_equal [{ids: [1002, 1003], reason: "guess"}], result.data[:low]
        end

        test "one failed call fails the whole comparison" do
          FakeTask.answers = [{groups: [{members: [1, 2], confidence: "high", reason: "a"}]}, :fail]

          result = compare(150)

          refute result.success?
          assert_equal ["boom"], result.errors
        end

        test "the ai chat of a call is returned" do
          chat = Object.new
          FakeTask.chat = chat

          assert_same chat, compare(5).data[:ai_chat]
        end
      end
    end
  end
end
