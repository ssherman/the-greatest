require "test_helper"

# == Schema Information
#
# Table name: books_merge_snapshots
#
#  id                                 :bigint           not null, primary key
#  added                              :jsonb            not null
#  affected_ranking_configuration_ids :bigint           default([]), not null, is an Array
#  after                              :jsonb            not null
#  before                             :jsonb            not null
#  item_type                          :string           not null
#  merged_via                         :integer
#  undo_note                          :text
#  undo_report                        :jsonb
#  undone_at                          :datetime
#  created_at                         :datetime         not null
#  updated_at                         :datetime         not null
#  merged_by_id                       :bigint
#  source_id                          :bigint           not null
#  target_id                          :bigint           not null
#  undone_by_id                       :bigint
#
# Indexes
#
#  index_books_merge_snapshots_live_source                 (item_type,source_id) UNIQUE WHERE (undone_at IS NULL)
#  index_books_merge_snapshots_on_created_at               (created_at)
#  index_books_merge_snapshots_on_item_type_and_target_id  (item_type,target_id)
#  index_books_merge_snapshots_on_merged_by_id             (merged_by_id)
#  index_books_merge_snapshots_on_undone_by_id             (undone_by_id)
#
# Foreign Keys
#
#  fk_rails_...  (merged_by_id => users.id) ON DELETE => nullify
#  fk_rails_...  (undone_by_id => users.id) ON DELETE => nullify
#
module Books
  class MergeSnapshotTest < ActiveSupport::TestCase
    def build_snapshot(source_id: 101, undone_at: nil)
      Books::MergeSnapshot.create!(item_type: "Books::Book", source_id: source_id, target_id: 202, undone_at: undone_at)
    end

    test "live excludes undone snapshots" do
      live = build_snapshot(source_id: 1)
      undone = build_snapshot(source_id: 2, undone_at: Time.current)

      assert_includes Books::MergeSnapshot.live, live
      assert_not_includes Books::MergeSnapshot.live, undone
    end

    test "two live snapshots for one source id are refused" do
      build_snapshot
      assert_raises(ActiveRecord::RecordNotUnique) { build_snapshot }
    end

    test "an undone snapshot does not block a new live one for the same source id" do
      build_snapshot(undone_at: Time.current)
      assert_nothing_raised { build_snapshot }
    end

    test "merged_via accepts the acting surface strings" do
      snapshot = Books::MergeSnapshot.create!(item_type: "Books::Book", source_id: 5, target_id: 6, merged_via: "api")
      assert snapshot.merged_via_api?
    end
  end
end
