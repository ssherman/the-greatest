# frozen_string_literal: true

require "test_helper"
require "rake"

class BooksCoversRakeTest < ActiveSupport::TestCase
  setup do
    unless Rake::Task.task_defined?("books:covers:resweep")
      Rake::Task.define_task(:environment) {} unless Rake::Task.task_defined?(:environment)
      silence_warnings { load Rails.root.join("lib/tasks/books/covers.rake").to_s }
    end
    @task = Rake::Task["books:covers:resweep"]
    @task.reenable
    @a = Books::Book.create!(title: "A")
    @b = Books::Book.create!(title: "B")
    [@a, @b].each do |book|
      Services::Books::Covers::Ledger.record(book: book, mode: :sourced, provider: "sweep", outcome: :nothing_to_apply, reason: "x")
      Services::Books::Covers::Ledger.record(book: book, mode: :agent, provider: "agent", outcome: :nothing_to_apply, reason: "x")
    end
  end

  def sweep_rows = Enrichment.where(kind: "books.cover", provider: "sweep")

  test "deletes the sweep rows of the given books only, after printing the count" do
    assert_output(/deleting 1 sweep rows for 1 books/) { @task.invoke(@a.id.to_s) }

    assert_equal [@b.id], sweep_rows.pluck(:enrichable_id)
    assert_equal 2, Enrichment.where(kind: "books.cover", provider: "agent").count
  end

  test "all deletes every book's sweep rows and leaves other providers" do
    assert_output(/deleting 2 sweep rows/) { @task.invoke("all") }

    assert_equal 0, sweep_rows.count
    assert_equal 2, Enrichment.where(kind: "books.cover", provider: "agent").count
  end

  test "aborts without an argument or with a non-numeric id" do
    assert_output(nil, /usage/) { assert_raises(SystemExit) { @task.invoke } }
    @task.reenable
    assert_output(nil, /usage/) { assert_raises(SystemExit) { @task.invoke("abc") } }
    assert_equal 2, sweep_rows.count
  end
end
