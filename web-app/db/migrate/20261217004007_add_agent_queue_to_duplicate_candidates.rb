class AddAgentQueueToDuplicateCandidates < ActiveRecord::Migration[8.1]
  # About 5,200 rows, so plain adds and an ordinary index are enough.
  def change
    add_column :duplicate_candidates, :lease_token, :string
    add_column :duplicate_candidates, :lease_expires_at, :datetime
    add_column :duplicate_candidates, :claims, :integer, default: 0, null: false
    add_column :duplicate_candidates, :needs_human_at, :datetime
    add_column :duplicate_candidates, :needs_human_reason, :text
    add_reference :duplicate_candidates, :claimed_by, foreign_key: {to_table: :users, on_delete: :nullify}, index: true
  end
end
