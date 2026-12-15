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

  test "drop_placeholders dry run names the books and writes nothing; APPLY=1 drops the rows" do
    task = Rake::Task["books:origin:drop_placeholders"]
    book = Books::Book.create!(title: "Rake Placeholder", first_published_year: 1900)
    Books::BookCountry.create!(book: book, country: books_countries(:french))
    Books::BookCountry.create!(book: book, country: books_countries(:unknown))

    task.reenable
    out, = assert_no_difference(-> { Books::BookCountry.count }) { capture_io { task.invoke } }
    assert_match(/DRY RUN/, out)
    assert_match(/#{book.id}/, out)

    task.reenable
    ENV["APPLY"] = "1"
    capture_io { task.invoke }
    assert_equal ["French"], book.reload.countries.map(&:name)
  ensure
    ENV.delete("APPLY")
  end
end
