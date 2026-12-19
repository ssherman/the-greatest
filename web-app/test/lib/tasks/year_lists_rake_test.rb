# frozen_string_literal: true

require "test_helper"
require "rake"

class YearListsRakeTest < ActiveSupport::TestCase
  setup do
    # Load only this task file; see DynamicListsRakeTest for why not load_tasks.
    unless Rake::Task.task_defined?("lists:backfill_covered_year")
      Rake::Task.define_task(:environment) {} unless Rake::Task.task_defined?(:environment)
      load Rails.root.join("lib/tasks/lists/year_lists.rake").to_s
    end

    @year = ranking_configurations(:books_year_2025)
    @year.update_column(:year, 2025)
  end

  def run_task(name, *args)
    Rake::Task[name].reenable
    capture_io { Rake::Task[name].invoke(*args) }
  end

  test "backfill sets covered_year from the year ranking and skips yearly awards" do
    list = ::Books::List.create!(name: "A list", status: :active)
    award = ::Books::List.create!(name: "An award", status: :active, yearly_award: true)
    RankedList.create!(list: list, ranking_configuration: @year, weight: 1)
    RankedList.create!(list: award, ranking_configuration: @year, weight: 1)

    out, = run_task("lists:backfill_covered_year")

    assert_equal 2025, list.reload.covered_year
    assert_nil award.reload.covered_year
    assert_match(/SKIP #{award.id}/, out)
  end

  test "backfill is idempotent" do
    list = ::Books::List.create!(name: "A list", status: :active)
    RankedList.create!(list: list, ranking_configuration: @year, weight: 1)
    run_task("lists:backfill_covered_year")

    out, = run_task("lists:backfill_covered_year")

    assert_match(/Backfilled 0 list/, out)
    assert_equal 2025, list.reload.covered_year
  end

  test "year_candidates writes a CSV with space-joined ranking ids" do
    list = ::Books::List.create!(name: "Best of 2019", status: :active)
    RankedList.create!(list: list, ranking_configuration: ranking_configurations(:books_global), weight: 1)
    path = Rails.root.join("tmp", "year-candidates-test-#{Process.pid}.csv").to_s

    out, = run_task("lists:year_candidates", path)

    rows = CSV.read(path, headers: true)
    row = rows.find { |r| r["id"] == list.id.to_s }
    assert_equal ranking_configurations(:books_global).id.to_s, row["ranking_ids"]
    assert_match(/Wrote \d+ candidate/, out)
  ensure
    FileUtils.rm_f(path)
  end
end
