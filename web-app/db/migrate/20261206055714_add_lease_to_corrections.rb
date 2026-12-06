class AddLeaseToCorrections < ActiveRecord::Migration[8.1]
  def change
    add_column :corrections, :lease_token, :string
    add_column :corrections, :lease_expires_at, :datetime
    add_column :corrections, :claims, :integer, default: 0, null: false
    add_reference :corrections, :claimed_by, foreign_key: {to_table: :users}
  end
end
