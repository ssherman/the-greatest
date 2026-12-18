# frozen_string_literal: true

require "test_helper"
require "zlib"

module Services
  module Books
    module AuthorDuplicates
      class EvaluateIncomingTest < ActiveSupport::TestCase
        # answers: incoming line => [title the AI names or nil, confidence], or :fail.
        class FakeTask
          class << self
            attr_accessor :answers, :calls
          end

          def initialize(incoming:, author_names:, book_lines:, parent: nil)
            @incoming = incoming
            self.class.calls << {incoming: incoming, author_names: author_names, book_lines: book_lines}
            @lines = book_lines
          end

          def call
            title, confidence = self.class.answers.fetch(@incoming)
            return Services::Ai::Result.new(success: false, error: "boom") if title == :fail
            return Services::Ai::Result.new(success: true, data: {number: 99, confidence: "high", reason: "off the list"}) if title == :out_of_range

            number = title && (@lines.index { |line| line.start_with?(title) } + 1)
            Services::Ai::Result.new(success: true, data: {number: number, confidence: confidence, reason: "because"})
          end
        end

        def book(id, title, **extra) = {id: id, title: title, subtitle: nil, alternate_titles: [], year: 1900, kind: "standalone", ranked: false}.merge(extra)

        setup do
          FakeTask.calls = []
          FakeTask.answers = {}
          @dir = Dir.mktmpdir
          @path = File.join(@dir, "cases.jsonl.gz")
          cases = [
            {set: "sample", author_id: 1, author: "Ann", not_duplicates: [], books: [
              book(1, "Alpha Uno", subtitle: "A Tale", alternate_titles: ["hidden"]), book(2, "Alpha One"), book(3, "Beta Uno"), book(4, "Beta One"),
              book(5, "Gamma Uno"), book(6, "Gamma One"), book(7, "Delta Uno"), book(8, "Delta One"),
              book(9, "Fresh Nine"), book(10, "Fresh Ten"), book(11, "Fresh Eleven"), book(12, "Fresh Twelve")
            ]},
            {set: "sample", author_id: 2, author: "Bob", not_duplicates: [], books: [book(21, "Same Title"), book(22, "same  title")]},
            {set: "sample", author_id: 3, author: "Cy", not_duplicates: [], books: [book(31, "Epsilon Uno"), book(32, "Epsilon One")]},
            {set: "dismissed", author_id: 4, author: "Di", not_duplicates: [], books: [book(41, "Zeta Uno"), book(42, "Zeta One"), book(43, "Zeta Other")]}
          ]
          Zlib::GzipWriter.open(@path) { |gz| cases.each { |c| gz.puts(c.to_json) } }
          FakeTask.answers = {
            "Alpha Uno: A Tale | 1900" => ["Alpha One", "high"],
            "Beta Uno | 1900" => ["Beta One", "medium"],
            "Gamma Uno | 1900" => ["Delta One", "high"],
            "Delta Uno | 1900" => [nil, nil],
            "Epsilon Uno | 1900" => [:fail, nil],
            "Fresh Nine | 1900" => [nil, nil],
            "Fresh Ten | 1900" => ["Fresh Twelve", "low"],
            "Fresh Eleven | 1900" => ["Fresh Nine", "high"]
          }
        end

        teardown { FileUtils.remove_entry(@dir) }

        PAIRS = [[1, 2], [3, 4], [5, 6], [7, 8], [31, 32], [21, 22], [41, 42]].freeze

        def run_it(pairs: PAIRS, progress: nil)
          EvaluateIncoming.call(path: @path, expected_pairs: pairs, task_class: FakeTask, progress: progress)
        end

        test "scores known probes, fresh probes and failures" do
          data = run_it.data

          assert_equal({asked: 4, right_high: 1, right_lower: 1, wrong_high: 1, none: 1, held_by_year: 0}, data[:known])
          assert_equal({asked: 3, matched_high: 1, matched_lower: 1, none: 1, held_by_year: 0}, data[:fresh])
          assert_equal [{kind: :known, author: "Cy", title: "Epsilon Uno", error: "boom"}], data[:failed]
        end

        test "equal titles and pairs outside the sample authors are counted as not asked, never as answers" do
          data = run_it.data

          assert_equal 1, data[:skipped_same_title]
          assert_equal [[41, 42]], data[:unplaced]
          assert_equal 8, FakeTask.calls.size
        end

        test "the incoming book is sent as title, subtitle and year without alternate titles and is not in its own list" do
          run_it

          call = FakeTask.calls.first
          assert_equal "Alpha Uno: A Tale | 1900", call[:incoming]
          assert_equal ["Ann"], call[:author_names]
          assert_equal 11, call[:book_lines].size
          assert_not call[:book_lines].any? { |line| line.start_with?("Alpha Uno") }
          assert_not call[:book_lines].any? { |line| line.include?("hidden") }
        end

        test "the first id of a pair is the incoming book and the second is the right answer" do
          FakeTask.answers = {"Alpha One | 1900" => ["Alpha Uno", "high"]}
          data = run_it(pairs: [[2, 1]]).data

          assert_equal 1, data[:known][:right_high]
          assert_equal "Alpha One | 1900", FakeTask.calls.first[:incoming]
        end

        test "fresh probes are the three lowest ids in no expected pair, for each author" do
          run_it
          fresh = FakeTask.calls.map { |call| call[:incoming] }.grep(/Fresh/)

          assert_equal ["Fresh Nine | 1900", "Fresh Ten | 1900", "Fresh Eleven | 1900"], fresh
        end

        test "details hold every probe that is not right at high or fresh none" do
          rows = run_it.data[:details]

          assert_equal %i[right_lower wrong_high none matched_lower matched_high], rows.map { |r| r[:kind] }
          wrong = rows.find { |r| r[:kind] == :wrong_high }
          assert_equal "Ann", wrong[:author]
          assert_equal "Gamma Uno", wrong[:incoming]
          assert_equal "Delta One", wrong[:named]
          assert_equal "Gamma One", wrong[:right]
          assert_equal ["high", "because"], [wrong[:confidence], wrong[:reason]]
          assert_nil rows.find { |r| r[:kind] == :matched_high }[:right]
        end

        # A second author whose books are years apart, so a high answer would be held back by the finder.
        def year_cases
          cases = [{set: "sample", author_id: 7, author: "Yves", not_duplicates: [], books: [
            book(71, "Yes Uno", year: 1950), book(72, "Yes One", year: 1960),
            book(73, "Near Uno", year: 1950), book(74, "Near One", year: 1952),
            book(75, "Gap Nine", year: 1990), book(76, "Gap Ten", year: 1900), book(77, "Gap Eleven", year: nil), book(78, "Gap Twelve", year: 1991)
          ]}]
          Zlib::GzipWriter.open(@path) { |gz| cases.each { |c| gz.puts(c.to_json) } }
        end

        test "a high answer more than two years from the named book is held_by_year, in known and in fresh, and in no other bucket" do
          year_cases
          FakeTask.answers = {
            "Yes Uno | 1950" => ["Yes One", "high"],
            "Near Uno | 1950" => ["Near One", "high"],
            "Gap Nine | 1990" => ["Gap Ten", "high"],
            "Gap Ten | 1900" => ["Gap Eleven", "high"],
            "Gap Eleven" => ["Gap Twelve", "high"]
          }
          data = run_it(pairs: [[71, 72], [73, 74]]).data

          assert_equal({asked: 2, right_high: 1, right_lower: 0, wrong_high: 0, none: 0, held_by_year: 1}, data[:known])
          assert_equal({asked: 3, matched_high: 2, matched_lower: 0, none: 0, held_by_year: 1}, data[:fresh])
          held = data[:details].select { |row| row[:kind] == :held_by_year }
          assert_equal [["Yes Uno", "Yes One"], ["Gap Nine", "Gap Ten"]].sort, held.map { |row| [row[:incoming], row[:named]] }.sort
          assert_equal %w[known fresh].sort, held.map { |row| row[:probe].to_s }.sort
        end

        test "a lower answer is never held_by_year" do
          year_cases
          FakeTask.answers = {"Yes Uno | 1950" => ["Yes One", "medium"], "Near Uno | 1950" => [nil, nil]}
          data = run_it(pairs: [[71, 72], [73, 74]]).data

          assert_equal 0, data[:known][:held_by_year]
          assert_equal 1, data[:known][:right_lower]
        end

        test "the rule is the finder's: one definition of a year conflict" do
          ::DataImporters::FinderBase.expects(:year_conflict?).with(1950, 1960).returns(true)
          ::DataImporters::FinderBase.stubs(:year_conflict?).with(1950, 1952).returns(false)
          year_cases
          FakeTask.answers = {"Yes Uno | 1950" => ["Yes One", "high"], "Near Uno | 1950" => [nil, nil]}

          assert_equal 1, run_it(pairs: [[71, 72], [73, 74]]).data[:known][:held_by_year]
        end

        test "an answer that is not in the list is a failure and counts in no bucket" do
          FakeTask.answers["Delta Uno | 1900"] = [:out_of_range, nil]
          data = run_it.data

          assert_equal 3, data[:known][:asked]
          assert_equal 2, data[:failed].size
          assert_match(/99/, data[:failed].find { |f| f[:title] == "Delta Uno" }[:error])
        end

        test "a call that raises is a failure and the run continues" do
          FakeTask.answers.delete("Beta Uno | 1900")
          data = run_it.data

          assert_equal 2, data[:failed].size
          assert_equal 3, data[:known][:asked]
          assert_equal 3, data[:fresh][:asked]
        end

        test "one progress line per probe" do
          lines = []
          run_it(progress: ->(line) { lines << line })

          assert_equal 8, lines.size
        end
      end
    end
  end
end
