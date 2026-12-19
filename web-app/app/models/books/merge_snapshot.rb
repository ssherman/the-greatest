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
class Books::MergeSnapshot < ApplicationRecord
  belongs_to :merged_by, class_name: "User", optional: true
  belongs_to :undone_by, class_name: "User", optional: true

  # Which surface ran the merge: the admin UI or the admin API/MCP. Same values as
  # DuplicateCandidate.resolved_via, so `merged_via: Current.acting_via` works.
  enum :merged_via, {admin_ui: 0, api: 1}, prefix: :merged_via

  scope :live, -> { where(undone_at: nil) }
end
