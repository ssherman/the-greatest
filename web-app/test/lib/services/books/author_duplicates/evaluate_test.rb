# frozen_string_literal: true

require "test_helper"
require "zlib"

module Services
  module Books
    module AuthorDuplicates
      class EvaluateTest < ActiveSupport::TestCase
        # Answers per author name; :fail makes that author's call fail.
        class FakeTask
          class << self
            attr_accessor :answers, :calls
          end

          def initialize(author_names:, book_lines:, hint_lines:, focus: nil, parent: nil)
            self.class.calls << {author_names: author_names, book_lines: book_lines, hint_lines: hint_lines}
            @name = author_names.first
          end

          def call
            answer = self.class.answers.fetch(@name, [])
            return Services::Ai::Result.new(success: false, error: "boom") if answer == :fail

            Services::Ai::Result.new(success: true, data: {groups: answer})
          end
        end

        def book(id, title, **extra) = {id: id, title: title, subtitle: nil, alternate_titles: [], year: 1900, kind: "standalone", ranked: false}.merge(extra)

        setup do
          FakeTask.calls = []
          FakeTask.answers = {}
          @dir = Dir.mktmpdir
          @path = File.join(@dir, "cases.jsonl.gz")
          cases = [
            {set: "sample", author_id: 1, author: "Ann", books: [book(1, "Zed", ranked: true), book(2, "Zed", ranked: true), book(3, "Beta"), book(4, "Gamma"), book(5, "Delta", kind: "collection")], not_duplicates: []},
            {set: "dismissed", author_id: 2, author: "Bob", books: [book(11, "Alpha"), book(12, "Alpha Two"), book(13, "Other")], not_duplicates: [[11, 12], [11, 13]]},
            {set: "dismissed", author_id: 3, author: "Cy", books: [book(21, "A"), book(22, "B")], not_duplicates: [[21, 22]]}
          ]
          Zlib::GzipWriter.open(@path) { |gz| cases.each { |c| gz.puts(c.to_json) } }
        end

        teardown { FileUtils.remove_entry(@dir) }

        def run_it(set: nil, progress: nil)
          Evaluate.call(path: @path, expected_pairs: [[2, 1], [3, 4], [99, 98]], task_class: FakeTask, set: set, progress: progress)
        end

        test "scores found, missed, extra, dismissed and failed" do
          FakeTask.answers = {
            "Ann" => [{members: [1, 2], confidence: "high", reason: "same"}, {members: [4, 5], confidence: "medium", reason: "maybe"}],
            "Bob" => [{members: [1, 2], confidence: "high", reason: "close"}],
            "Cy" => :fail
          }
          data = run_it.data

          assert_equal 2, data[:expected]
          assert_equal 1, data[:found]
          assert_equal [[3, 4]], data[:missed]
          assert_equal [[4, 5]], data[:extra]
          assert_equal 2, data[:dismissed]
          assert_equal [[11, 12]], data[:dismissed_grouped]
          assert_equal [{author: "Cy", error: "boom"}], data[:failed]
        end

        test "low confidence groups count for nothing and a group of three counts each pair" do
          FakeTask.answers = {"Ann" => [{members: [3, 4, 5], confidence: "high", reason: "r"}, {members: [1, 2], confidence: "low", reason: "r"}]}
          data = run_it.data

          assert_equal 1, data[:found]
          assert_equal [[3, 5], [4, 5]], data[:extra]
        end

        test "the AI sees books ranked first then by title, hints from titles only, collections marked" do
          run_it(set: "sample")

          lines = FakeTask.calls.first[:book_lines]
          assert_equal %w[Zed Zed Beta Delta Gamma], lines.map { |l| l.split(" | ").first }
          assert_match(/Same title: 1, 2/, FakeTask.calls.first[:hint_lines].join)
          assert_match(/collection/, lines[3])
        end

        test "a pair held by two cases is found once" do
          Zlib::GzipWriter.open(@path, nil, nil) do |gz|
            2.times { |n| gz.puts({set: "sample", author_id: n, author: "Twin#{n}", books: [book(1, "A"), book(2, "A")], not_duplicates: []}.to_json) }
          end
          FakeTask.answers = {"Twin0" => [{members: [1, 2], confidence: "high", reason: "r"}], "Twin1" => [{members: [1, 2], confidence: "high", reason: "r"}]}
          data = Evaluate.call(path: @path, expected_pairs: [[1, 2]], task_class: FakeTask).data

          assert_equal [1, 1], [data[:expected], data[:found]]
        end

        test "set runs half the cases" do
          run_it(set: "dismissed")

          assert_equal [["Bob"], ["Cy"]], FakeTask.calls.map { |c| c[:author_names] }
        end

        test "expected pairs are limited to those inside a loaded case" do
          data = run_it(set: "dismissed").data

          assert_equal 0, data[:expected]
          assert_empty data[:missed]
        end

        test "details give a reader the author, titles, reason and confidence of every listed pair" do
          FakeTask.answers = {"Ann" => [{members: [4, 5], confidence: "medium", reason: "maybe"}], "Bob" => [{members: [1, 2], confidence: "high", reason: "close"}]}
          details = run_it.data[:details]

          extra = details.find { |d| d[:kind] == :extra }
          assert_equal({author: "Ann", pair: [4, 5], titles: ["Gamma", "Delta"], reason: "maybe", confidence: "medium"}, extra.except(:kind))
          grouped = details.find { |d| d[:kind] == :dismissed_grouped }
          assert_equal ["Bob", [11, 12], "close", "high"], grouped.values_at(:author, :pair, :reason, :confidence)
          missed = details.select { |d| d[:kind] == :missed }
          assert_equal [[1, 2], [3, 4]], missed.map { |d| d[:pair] }.sort
          assert_equal "Ann", missed.find { |d| d[:pair] == [1, 2] }[:author]
          assert_nil missed.first[:reason]
        end

        test "progress is reported once per author" do
          lines = []
          run_it(progress: ->(line) { lines << line })

          assert_equal 3, lines.size
          assert_match(/Ann/, lines.first)
        end
      end
    end
  end
end
