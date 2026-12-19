# frozen_string_literal: true

require "test_helper"
require "rake"

class BooksMergeSnapshotsRakeTest < ActiveSupport::TestCase
  TYPE = "Books::Book"
  FromBackup = Services::Books::MergeSnapshots::FromBackup

  setup do
    # Load only this one rake file (see penalties_rake_test.rb for why not
    # Rails.application.load_tasks).
    unless Rake::Task.task_defined?("books:merge_snapshots:capture")
      Rake::Task.define_task(:environment) {} unless Rake::Task.task_defined?(:environment)
      silence_warnings { load Rails.root.join("lib/tasks/books/merge_snapshots.rake").to_s }
    end
    @capture = Rake::Task["books:merge_snapshots:capture"]
    @load = Rake::Task["books:merge_snapshots:load_from_backup"]
    [@capture, @load].each(&:reenable)

    @source = books_books(:crime_and_punishment)
    @target = books_books(:war_and_peace)
    @dir = Dir.mktmpdir
    @path = File.join(@dir, "backup.json")
    @merged_at = "2026-12-19T00:43:08Z"
  end

  teardown { FileUtils.remove_entry(@dir) if @dir }

  test "capture writes the source and survivor rows as JSON" do
    ::Books::Edition.create!(book: @source, title: "Pevear translation")

    assert_output(/books_editions/) { @capture.invoke(TYPE, @source.id.to_s, @target.id.to_s, @path) }

    written = JSON.parse(File.read(@path))
    expected = JSON.parse(JSON.generate(FromBackup.capture(item_type: TYPE, source_id: @source.id, target_id: @target.id)))
    assert_equal expected, written
  end

  test "load_from_backup creates the live snapshot from FromBackup and prints its counts" do
    File.write(@path, JSON.generate({"source" => {}, "survivor" => {}}))
    data = {
      before: {"books_books" => [{"id" => @source.id}, {"id" => @target.id}]},
      after: {"books_books" => [{"id" => @target.id}]},
      added: {"identifiers" => [1, 2]},
      affected_ranking_configuration_ids: [7]
    }
    FromBackup.expects(:call)
      .with(backup: {"source" => {}, "survivor" => {}}, item_type: TYPE, source_id: @source.id.to_s,
        target_id: @target.id.to_s, merged_at: @merged_at)
      .returns(FromBackup::Result.new(success?: true, data: data, errors: []))

    assert_output(/books_books\s+before 2\s+after 1\s+added 0.*identifiers\s+before 0\s+after 0\s+added 2/m) do
      @load.invoke(TYPE, @source.id.to_s, @target.id.to_s, @merged_at, @path)
    end

    snapshot = Books::MergeSnapshot.live.find_by!(item_type: TYPE, source_id: @source.id)
    assert snapshot.merged_via_api?
    assert_equal [@target.id, data[:before], data[:after], data[:added], [7]],
      [snapshot.target_id, snapshot.before, snapshot.after, snapshot.added, snapshot.affected_ranking_configuration_ids]
  end

  test "load_from_backup prints the ids it will delete, reinsert and the columns it will change" do
    File.write(@path, JSON.generate({"source" => {}, "survivor" => {}}))
    data = {
      before: {"books_books" => [{"id" => 11, "title" => "Old", "updated_at" => "x"}, {"id" => 12, "title" => "Same"}]},
      after: {"books_books" => [{"id" => 11, "title" => "New", "updated_at" => "y"}]},
      added: {"identifiers" => [91, 92]},
      affected_ranking_configuration_ids: []
    }
    FromBackup.expects(:call).returns(FromBackup::Result.new(success?: true, data: data, errors: []))

    output, = capture_io { @load.invoke(TYPE, @source.id.to_s, @target.id.to_s, @merged_at, @path) }

    assert_match(/will be deleted.*\[91, 92\]/, output)
    assert_match(/will be reinserted.*\[12\]/, output)
    assert_match(/id 11 changes back: title: "New" -> "Old"/, output)
    assert_no_match(/updated_at: /, output)
  end

  test "load_from_backup refuses when a live snapshot already exists for the source" do
    File.write(@path, JSON.generate({"source" => {}, "survivor" => {}}))
    Books::MergeSnapshot.create!(item_type: TYPE, source_id: @source.id, target_id: @target.id, before: {}, after: {}, added: {})
    FromBackup.expects(:call).never

    error = assert_raises(RuntimeError) { @load.invoke(TYPE, @source.id.to_s, @target.id.to_s, @merged_at, @path) }

    assert_match(/live snapshot/, error.message)
    assert_equal 1, Books::MergeSnapshot.where(item_type: TYPE, source_id: @source.id).count
  end

  test "load_from_backup raises FromBackup's errors and creates nothing" do
    File.write(@path, JSON.generate({"source" => {}, "survivor" => {}}))
    FromBackup.expects(:call).returns(FromBackup::Result.new(success?: false, data: nil, errors: ["no source row"]))

    error = assert_raises(RuntimeError) { @load.invoke(TYPE, @source.id.to_s, @target.id.to_s, @merged_at, @path) }

    assert_match(/no source row/, error.message)
    assert_not Books::MergeSnapshot.exists?(item_type: TYPE, source_id: @source.id)
  end
end
