# frozen_string_literal: true

require "test_helper"
require "rake"

class BooksCountriesRakeTest < ActiveSupport::TestCase
  setup do
    Rake::Task.define_task(:environment) {} unless Rake::Task.task_defined?(:environment)
    silence_warnings { load Rails.root.join("lib/tasks/books/countries.rake").to_s } unless Rake::Task.task_defined?("books:countries:western_baseline")
    @task = Rake::Task["books:countries:western_baseline"]
    @task.reenable
    @list = Books::List.create!(name: "Rake Baseline", status: :approved)
    ListItem.create!(list: @list, listable: books_books(:of_mice_and_men), position: 1)
  end

  test "western_baseline prints a CSV with a header and a row per list" do
    out, = capture_io { @task.invoke }

    lines = out.lines.map(&:chomp)
    assert_equal "list_id,name,percentage_western", lines.first
    assert_includes lines, "#{@list.id},Rake Baseline,0.0"
  end

  test "western_baseline writes to OUT" do
    path = File.join(Dir.mktmpdir, "baseline.csv")
    ENV["OUT"] = path
    capture_io { @task.invoke }

    assert_includes File.read(path), "Rake Baseline"
  ensure
    ENV.delete("OUT")
  end
end
