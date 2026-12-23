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

  test "backfill sets covered_year and clears yearly_award on a plain year-ranking list" do
    list = ::Books::List.create!(name: "A list", status: :active, yearly_award: true)
    RankedList.create!(list: list, ranking_configuration: @year, weight: 1)

    out, = run_task("lists:backfill_covered_year")

    assert_equal 2025, list.reload.covered_year
    assert_not list.yearly_award?
    assert_match(/CLEARED yearly_award on #{list.id}/, out)
  end

  test "backfill skips an award-named list" do
    award = ::Books::List.create!(name: "Booker Prize 2025 Shortlist", status: :active, yearly_award: true)
    RankedList.create!(list: award, ranking_configuration: @year, weight: 1)

    out, = run_task("lists:backfill_covered_year")

    assert_nil award.reload.covered_year
    assert award.yearly_award?
    assert_match(/SKIP #{award.id}.*award-like name/, out)
  end

  test "backfill skips a list also on the main ranking and keeps yearly_award" do
    list = ::Books::List.create!(name: "A list", status: :active, yearly_award: true)
    RankedList.create!(list: list, ranking_configuration: @year, weight: 1)
    RankedList.create!(list: list, ranking_configuration: ranking_configurations(:books_global), weight: 1)

    run_task("lists:backfill_covered_year")

    assert_nil list.reload.covered_year
    assert list.yearly_award?
  end

  test "backfill skips a list also on a user ranking" do
    list = ::Books::List.create!(name: "A list", status: :active, yearly_award: true)
    RankedList.create!(list: list, ranking_configuration: @year, weight: 1)
    RankedList.create!(list: list, ranking_configuration: ranking_configurations(:books_user_shared), weight: 1)

    out, = run_task("lists:backfill_covered_year")

    assert_nil list.reload.covered_year
    assert list.yearly_award?
    assert_match(/SKIP #{list.id}/, out)
  end

  test "backfill skips a list on two year rankings, once" do
    other = ::Books::RankingConfiguration.create!(name: "The Best Books of 2024", global: true, primary: false, year: 2024)
    list = ::Books::List.create!(name: "A list", status: :active)
    RankedList.create!(list: list, ranking_configuration: @year, weight: 1)
    RankedList.create!(list: list, ranking_configuration: other, weight: 1)

    out, = run_task("lists:backfill_covered_year")

    assert_nil list.reload.covered_year
    assert_equal 1, out.scan(/SKIP #{list.id} /).size
    assert_match(/on 2 year rankings/, out)
  end

  test "backfill reports an invalid list and carries on" do
    bad = ::Books::List.create!(name: "Bad", status: :active)
    good = ::Books::List.create!(name: "Good", status: :active)
    bad.update_columns(url: " https://example.com")
    RankedList.create!(list: bad, ranking_configuration: @year, weight: 1)
    RankedList.create!(list: good, ranking_configuration: @year, weight: 1)

    out, = run_task("lists:backfill_covered_year")

    assert_nil bad.reload.covered_year
    assert_equal 2025, good.reload.covered_year
    assert_match(/FAILED #{bad.id} /, out)
    assert_match(/failed 1\./, out)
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

  test "missing_years lists every list without a year and changes nothing" do
    active = undated_list("Undated active", status: :active)
    waiting = undated_list("Undated waiting", status: :unapproved)
    dated = ::Books::List.create!(name: "Dated", status: :active, year_published: 1999)

    out, = run_task("lists:missing_years")

    assert_match(/#{active.id}.*Undated active/, out)
    assert_match(/#{waiting.id}.*Undated waiting/, out)
    assert_no_match(/^\s*#{dated.id}\b/, out)
    assert_nil active.reload.year_published
  end

  test "default_missing_years dates active lists only, invalid ones included" do
    active = undated_list("Undated active", status: :active)
    active.update_column(:url, " https://example.com")
    album_list = undated_list("Undated albums", status: :active, klass: ::Music::Albums::List)
    waiting = undated_list("Undated waiting", status: :unapproved)
    dated = ::Books::List.create!(name: "Dated", status: :active, year_published: 1999)

    travel_to(Date.new(2026, 6, 1)) { run_task("lists:default_missing_years") }

    assert_equal 2026, active.reload.year_published
    assert_equal 2026, album_list.reload.year_published
    assert_nil waiting.reload.year_published
    assert_equal 1999, dated.reload.year_published
  end

  # The model dates a list as it goes active, so an undated active row has to be written around it.
  def undated_list(name, status:, klass: ::Books::List)
    klass.create!(name: name, status: status).tap { |list| list.update_column(:year_published, nil) }
  end
end
