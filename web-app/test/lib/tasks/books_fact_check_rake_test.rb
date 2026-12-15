# frozen_string_literal: true

require "test_helper"
require "rake"

class BooksFactCheckRakeTest < ActiveSupport::TestCase
  setup do
    unless Rake::Task.task_defined?("books:fact_check:replay_held")
      Rake::Task.define_task(:environment) {} unless Rake::Task.task_defined?(:environment)
      silence_warnings { load Rails.root.join("lib/tasks/books/fact_check.rake").to_s }
    end
    @task = Rake::Task["books:fact_check:replay_held"]
    @task.reenable
  end

  def result_with(**data)
    ::Services::Books::FactCheck::ReplayHeld::Result.new(success?: true, data: data, errors: [])
  end

  test "dry run by default" do
    ::Services::Books::FactCheck::ReplayHeld.expects(:call).with(apply: false).returns(result_with(lines: [], written: 0, skipped: 0))

    assert_output(/Would write: 0, skipped: 0/) { @task.invoke }
  end

  test "APPLY=1 writes and prints each line" do
    ENV["APPLY"] = "1"
    line = ::Services::Books::FactCheck::ReplayHeld::Line.new(enrichment_id: 1, book_id: 7, field: "title", old: "a", new: "A",
      outcome: "written", reason: "corrected")
    ::Services::Books::FactCheck::ReplayHeld.expects(:call).with(apply: true).returns(result_with(lines: [line], written: 1, skipped: 0))

    assert_output(/book 7 title: "a" -> "A" \[written corrected\].*Written: 1, skipped: 0/m) { @task.invoke }
  ensure
    ENV.delete("APPLY")
  end
end
