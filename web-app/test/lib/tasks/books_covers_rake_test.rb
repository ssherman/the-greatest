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

  test "remove_junk dry run prints the breakdown by parent type and takes a reason" do
    @junk_task = Rake::Task["books:covers:remove_junk"]
    @junk_task.reenable
    Services::Books::Covers::RemoveJunk.expects(:call).with(only_reason: "too_small").returns(
      Services::Books::Covers::RemoveJunk::Result.new(success?: true, errors: [], data: {
        by_size: {"60x40" => 2}, by_month: {}, by_parent_type: {"Books::Book" => 2},
        by_size_by_parent_type: {"Books::Book" => {"60x40" => 2}}, unknown_dimensions: 0, destroyed: 0
      })
    )

    assert_output(/too_small only.*by parent type: \{"Books::Book" => 2\}.*by size, Books::Book/m) { @junk_task.invoke("dry_run", "too_small") }
  end

  test "remove_junk apply queues the job with the reason, and an unknown reason aborts" do
    @junk_task = Rake::Task["books:covers:remove_junk"]
    @junk_task.reenable
    Books::Covers::RemoveJunkJob.expects(:perform_async).with(nil, "bad_shape")
    assert_output(/queued/) { @junk_task.invoke("apply", "bad_shape") }

    @junk_task.reenable
    assert_output(nil, /usage/) { assert_raises(SystemExit) { @junk_task.invoke("apply", "nope") } }
  end

  test "sweep_status prints the pacing state and changes nothing" do
    sweep = Services::Books::Covers::Sweep
    parked = sweep::Parked.new(redis: Books::OpenLibrary::FakeRedis.new)
    parked.add(7, [7, 70])
    in_flight = sweep::InFlight.new(redis: Books::OpenLibrary::FakeRedis.new)
    in_flight.add([7, 8])
    budget = sweep::FetchBudget.new(redis: Books::OpenLibrary::FakeRedis.new)
    budget.take!
    sweep::Parked.stubs(:new).returns(parked)
    sweep::InFlight.stubs(:new).returns(in_flight)
    sweep::FetchBudget.stubs(:new).returns(budget)
    fetching = sweep::Fetching.new(redis: Books::OpenLibrary::FakeRedis.new)
    sweep::Fetching.stubs(:new).returns(fetching)
    config = ActiveSupport::OrderedOptions.new.merge(fetch_interval: 15, daily_fetch_cap: 1_500, block_cooldown: 6.hours.to_i)
    gate = Books::Goodreads::FetchGate.new(redis: Books::OpenLibrary::FakeRedis.new, config: config)
    gate.block!
    Books::Goodreads::FetchGate.stubs(:new).returns(gate)
    Sidekiq::Queue.stubs(:new).with("book_covers").returns(stub(size: 12))
    task = Rake::Task["books:covers:sweep_status"]
    task.reenable

    assert_output(/sweep enabled: (yes|no)\n.*budget today: 1 used.*refusing ordinary turns.*fetching slots: 0 of \d+\nparked: 1\n  book 7 parked at .*in flight: 2\nbook_covers queue: 12/m) { task.invoke }

    assert_equal [7], parked.ids
  end
end
