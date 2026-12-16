class AddAgentQueueToMatchDecisions < ActiveRecord::Migration[8.1]
  # Plain column adds with no default rewrite, and the foreign key is added
  # NOT VALID so it takes only a brief lock; the next migration validates it.
  def change
    add_column :match_decisions, :lease_token, :string
    add_column :match_decisions, :lease_expires_at, :datetime
    add_column :match_decisions, :claimed_by_id, :bigint
    add_column :match_decisions, :claims, :integer, default: 0, null: false
    add_column :match_decisions, :needs_human_at, :datetime
    add_column :match_decisions, :needs_human_reason, :text
    add_foreign_key :match_decisions, :users, column: :claimed_by_id, on_delete: :nullify, validate: false
  end
end
