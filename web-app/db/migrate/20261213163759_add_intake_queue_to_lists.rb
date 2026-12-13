class AddIntakeQueueToLists < ActiveRecord::Migration[8.1]
  def change
    add_column :lists, :lease_token, :string
    add_column :lists, :lease_expires_at, :datetime
    add_reference :lists, :claimed_by, foreign_key: {to_table: :users}, null: true
    add_column :lists, :claims, :integer, default: 0, null: false
    add_column :lists, :needs_human_at, :datetime
  end
end
