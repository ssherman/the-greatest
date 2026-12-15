# frozen_string_literal: true

require "test_helper"
require "rake"

class BooksMatchDecisionsRakeTest < ActiveSupport::TestCase
  SERVICE = Services::MatchDecisions::UnflagConfidentCreates

  setup do
    unless Rake::Task.task_defined?("books:match_decisions:unflag_confident_creates")
      Rake::Task.define_task(:environment) {} unless Rake::Task.task_defined?(:environment)
      silence_warnings { load Rails.root.join("lib/tasks/books/match_decisions.rake").to_s }
    end
    @task = Rake::Task["books:match_decisions:unflag_confident_creates"]
    @task.reenable
  end

  def result(applied)
    SERVICE::Result.new(success?: true, errors: [], data: {total: 3, by_subject: {"Books::BookSubmission" => 3}, applied: applied})
  end

  test "a dry run prints the total and one line per subject type" do
    SERVICE.expects(:call).with(apply: false).returns(result(false))
    assert_output(/DRY RUN.*: 3.*Books::BookSubmission: 3/m) { @task.invoke }
  end

  test "APPLY=1 applies" do
    previous = ENV["APPLY"]
    ENV["APPLY"] = "1"
    SERVICE.expects(:call).with(apply: true).returns(result(true))
    assert_output(/Applied/) { @task.invoke }
  ensure
    ENV["APPLY"] = previous
  end
end
