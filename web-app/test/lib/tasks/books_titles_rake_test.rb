# frozen_string_literal: true

require "test_helper"
require "rake"

class BooksTitlesRakeTest < ActiveSupport::TestCase
  setup do
    unless Rake::Task.task_defined?("books:titles:clear_duplicate_subtitles")
      Rake::Task.define_task(:environment) {} unless Rake::Task.task_defined?(:environment)
      silence_warnings { load Rails.root.join("lib/tasks/books/titles.rake").to_s }
    end
    @task = Rake::Task["books:titles:clear_duplicate_subtitles"]
    @task.reenable
    Sidekiq::Job.clear_all
    @book = Books::Book.create!(title: "Whatever It Takes: Geoffrey Canada's Quest", subtitle: "Geoffrey Canada's Quest")
  end

  teardown { ENV.delete("APPLY") }

  test "without APPLY it prints the count and enqueues nothing" do
    Sidekiq::Testing.fake! do
      assert_output(/would clear 1 books/) { @task.invoke }
      assert_equal 0, Books::ClearDuplicateSubtitlesJob.jobs.size
    end
    assert_equal "Geoffrey Canada's Quest", @book.reload.subtitle
  end

  test "with APPLY it enqueues the job" do
    ENV["APPLY"] = "1"
    Sidekiq::Testing.fake! do
      assert_output(/queued Books::ClearDuplicateSubtitlesJob/) { @task.invoke }
      assert_equal 1, Books::ClearDuplicateSubtitlesJob.jobs.size
    end
    assert_equal "Geoffrey Canada's Quest", @book.reload.subtitle
  end
end
