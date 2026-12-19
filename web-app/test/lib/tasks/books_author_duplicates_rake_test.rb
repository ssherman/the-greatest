# frozen_string_literal: true

require "test_helper"
require "rake"

class BooksAuthorDuplicatesRakeTest < ActiveSupport::TestCase
  setup do
    unless Rake::Task.task_defined?("books:author_duplicates:evaluate")
      Rake::Task.define_task(:environment) {} unless Rake::Task.task_defined?(:environment)
      silence_warnings { load Rails.root.join("lib/tasks/books/author_duplicates.rake").to_s }
    end
    @task = Rake::Task["books:author_duplicates:evaluate"]
    @task.reenable
  end

  teardown { ENV.delete("SET") }

  test "prints the counts and each pair a person has to read" do
    data = {expected: 35, found: 30, missed: [[1, 2]], extra: [[3, 4]], dismissed: 85, dismissed_grouped: [], failed: [],
            details: [{kind: :missed, author: "Ann", pair: [1, 2], titles: ["A", "B"], reason: nil, confidence: nil},
              {kind: :extra, author: "Bob", pair: [3, 4], titles: ["C", "D"], reason: "same book", confidence: "high"}]}
    Services::Books::AuthorDuplicates::Evaluate.expects(:call).with { |args| args[:set].nil? && args[:expected_pairs].size == 35 }
      .returns(Services::Books::AuthorDuplicates::Evaluate::Result.new(success?: true, data: data, errors: []))

    out, = capture_io { @task.invoke }

    assert_match(/found: 30 of 35/, out)
    assert_match(/grouped: 0 of 85/, out)
    assert_match(/Ann: 1-2/, out)
    assert_match(/high: same book/, out)
  end

  test "evaluate_incoming prints the held_by_year bucket for known and for new books" do
    data = {known: {asked: 3, right_high: 1, right_lower: 0, wrong_high: 0, none: 1, held_by_year: 1},
            fresh: {asked: 2, matched_high: 0, matched_lower: 0, none: 1, held_by_year: 1},
            failed: [], skipped_same_title: 0, unplaced: [], details: []}
    Services::Books::AuthorDuplicates::EvaluateIncoming.stubs(:call)
      .returns(Services::Books::AuthorDuplicates::EvaluateIncoming::Result.new(success?: true, data: data, errors: []))
    task = Rake::Task["books:author_duplicates:evaluate_incoming"]
    task.reenable

    out, = capture_io { task.invoke }

    assert_equal 2, out.scan("held_by_year: 1").size
  end

  test "says the scores are incomplete, with the error, when an author failed" do
    data = {expected: 0, found: 0, missed: [], extra: [], dismissed: 0, dismissed_grouped: [], details: [], failed: [{author: "Cy", error: "boom"}]}
    Services::Books::AuthorDuplicates::Evaluate.stubs(:call)
      .returns(Services::Books::AuthorDuplicates::Evaluate::Result.new(success?: true, data: data, errors: []))

    out, = capture_io { @task.invoke }

    assert_match(/INCOMPLETE: 1 author failed/, out)
    assert_match(/Cy: boom/, out)
  end

  test "SET runs half and a bad SET aborts" do
    ENV["SET"] = "sample"
    Services::Books::AuthorDuplicates::Evaluate.expects(:call).with { |args| args[:set] == "sample" }
      .returns(Services::Books::AuthorDuplicates::Evaluate::Result.new(success?: true, errors: [], data: {expected: 0, found: 0, missed: [], extra: [], dismissed: 0, dismissed_grouped: [], failed: [], details: []}))
    capture_io { @task.invoke }

    @task.reenable
    ENV["SET"] = "nope"
    assert_output(nil, /SET must be/) { assert_raises(SystemExit) { @task.invoke } }
  end

  class CommandsTest < ActiveSupport::TestCase
    setup do
      unless Rake::Task.task_defined?("books:author_duplicates:check")
        Rake::Task.define_task(:environment) {} unless Rake::Task.task_defined?(:environment)
        silence_warnings { load Rails.root.join("lib/tasks/books/author_duplicates.rake").to_s }
      end
      @check = Rake::Task["books:author_duplicates:check"]
      @check.reenable
      @settings = Rails.configuration.x.author_duplicates
      @original = @settings.enabled
      @settings.enabled = false
      Books::AuthorDuplicates::CheckAuthorJob.jobs.clear
    end

    teardown { @settings.enabled = @original }

    test "a count enqueues that many due authors, with the setting off" do
      Services::Books::AuthorDuplicates::DueAuthors.expects(:ids).with(limit: 2).returns([7, 8])
      Sidekiq::Testing.fake! do
        assert_output(/enqueued 2/) { @check.invoke("2") }
        assert_equal [7, 8], Books::AuthorDuplicates::CheckAuthorJob.jobs.map { |j| j["args"].first }
      end
    end

    test "queues nothing and says so while the failure brake is on" do
      Services::Books::AuthorDuplicates::FailureBrake.stubs(:on?).returns(true)
      Services::Books::AuthorDuplicates::DueAuthors.expects(:ids).never
      Sidekiq::Testing.fake! do
        assert_output(/paused/) { @check.invoke("2") }
        assert_empty Books::AuthorDuplicates::CheckAuthorJob.jobs
      end
    end

    test "a slug enqueues that author whether due or not" do
      author = ::Books::Author.create!(name: "Jane Quill")
      Services::Books::AuthorDuplicates::DueAuthors.expects(:ids).never
      Sidekiq::Testing.fake! do
        assert_output(/enqueued/) { @check.invoke(author.slug) }
        assert_equal [author.id], Books::AuthorDuplicates::CheckAuthorJob.jobs.map { |j| j["args"].first }
      end
    end

    test "anything else aborts with usage and enqueues nothing" do
      Sidekiq::Testing.fake! do
        assert_output(nil, /usage: books:author_duplicates:check/) do
          assert_raises(SystemExit) { @check.invoke("no-such-author-anywhere") }
        end
        assert_empty Books::AuthorDuplicates::CheckAuthorJob.jobs
      end
    end

    test "no argument aborts with usage" do
      assert_output(nil, /usage/) { assert_raises(SystemExit) { @check.invoke } }
    end

    test "status prints the report" do
      Services::Books::AuthorDuplicates::Status.expects(:call).returns("report")
      status = Rake::Task["books:author_duplicates:status"]
      status.reenable
      assert_output(/report/) { status.invoke }
    end

    test "import_matches prints a count and one block for each match, over the given days" do
      Services::Books::AuthorDuplicates::ImportMatches.expects(:call).with { |args| args[:since].between?(3.days.ago - 1.minute, 3.days.ago + 1.minute) }.returns([
        {decision_id: 5, created_at: Time.utc(2026, 12, 17, 10), confidence: "high", incoming_title: "Guerra e pace",
         incoming_authors: ["Leo Tolstoy"], incoming_year: 1869, book_id: 9, book_title: "War and Peace",
         book_authors: ["Leo Tolstoy"], book_year: 1869, subject: "Books::GoodreadsEdition#3", reason: "Same work as a book we hold by this author: x"}
      ])
      Services::Books::AuthorDuplicates::ImportMatches.stubs(:count).returns(1)
      task = Rake::Task["books:author_duplicates:import_matches"]
      task.reenable

      out, = capture_io { task.invoke("3") }

      assert_match(/1 import matched to a book we hold in the last 3 days/, out)
      assert_match(/Guerra e pace/, out)
      assert_match(/War and Peace/, out)
      assert_match(/Books::GoodreadsEdition#3/, out)
      assert_match(/decision 5/, out)
    end

    test "import_matches says so when there are none, and defaults to 7 days" do
      Services::Books::AuthorDuplicates::ImportMatches.expects(:call).with { |args| args[:since].between?(7.days.ago - 1.minute, 7.days.ago + 1.minute) }.returns([])
      Services::Books::AuthorDuplicates::ImportMatches.stubs(:count).returns(0)
      task = Rake::Task["books:author_duplicates:import_matches"]
      task.reenable

      out, = capture_io { task.invoke }

      assert_match(/0 imports matched to a book we hold in the last 7 days/, out)
      refute_match(/showing/, out)
    end

    def import_match_row(id)
      {decision_id: id, created_at: Time.utc(2026, 12, 17, 10), confidence: "high", incoming_title: "Title #{id}",
       incoming_authors: ["Leo Tolstoy"], incoming_year: 1869, book_id: 9, book_title: "War and Peace",
       book_authors: ["Leo Tolstoy"], book_year: 1869, subject: nil, reason: "Same work as a book we hold by this author: x"}
    end

    test "import_matches gives the whole count and says how to see the rest when it shows only the newest" do
      matches = Services::Books::AuthorDuplicates::ImportMatches
      matches.expects(:call).with { |args| args[:limit] == 200 }.returns([import_match_row(1), import_match_row(2)])
      matches.expects(:count).with { |args| args[:since].between?(7.days.ago - 1.minute, 7.days.ago + 1.minute) }.returns(512)
      task = Rake::Task["books:author_duplicates:import_matches"]
      task.reenable

      out, = capture_io { task.invoke }

      assert_match(/512 imports matched to a book we hold in the last 7 days/, out)
      assert_match(/showing the newest 2/, out)
      assert_includes out, 'bin/rails "books:author_duplicates:import_matches[7,512]"'
    end

    test "import_matches takes how many to show as its second argument" do
      matches = Services::Books::AuthorDuplicates::ImportMatches
      matches.expects(:call).with { |args| args[:limit] == 1000 }.returns([import_match_row(1)])
      matches.stubs(:count).returns(1)
      task = Rake::Task["books:author_duplicates:import_matches"]
      task.reenable

      out, = capture_io { task.invoke("30", "1000") }

      assert_match(/1 import matched to a book we hold in the last 30 days/, out)
      refute_match(/showing/, out)
    end

    test "import_matches aborts on a count that is not a positive number" do
      Services::Books::AuthorDuplicates::ImportMatches.expects(:call).never
      task = Rake::Task["books:author_duplicates:import_matches"]
      task.reenable

      assert_output(nil, /usage/) { assert_raises(SystemExit) { task.invoke("7", "lots") } }
    end
  end
end
