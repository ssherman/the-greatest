require "test_helper"

module Books
  class PruneMergeSnapshotsJobTest < ActiveSupport::TestCase
    test "deletes snapshots older than 90 days and keeps newer ones" do
      old = MergeSnapshot.create!(item_type: "Books::Book", source_id: 1, target_id: 2)
      recent = MergeSnapshot.create!(item_type: "Books::Book", source_id: 3, target_id: 4)
      old.update_columns(created_at: 91.days.ago)
      recent.update_columns(created_at: 89.days.ago)

      PruneMergeSnapshotsJob.new.perform

      assert_not MergeSnapshot.exists?(old.id)
      assert MergeSnapshot.exists?(recent.id)
    end

    test "is scheduled daily as books_prune_merge_snapshots" do
      entry = YAML.load_file(Rails.root.join("config/schedule.yml")).fetch("books_prune_merge_snapshots")
      assert_equal "Books::PruneMergeSnapshotsJob", entry["class"]
      assert_equal "30 4 * * *", entry["cron"]
      assert_equal PruneMergeSnapshotsJob, entry["class"].constantize
    end
  end
end
