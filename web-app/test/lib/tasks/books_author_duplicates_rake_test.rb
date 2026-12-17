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
end
