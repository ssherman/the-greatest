class IndexMatchDecisionsClaimedBy < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  # Safe to run again after a partial failure: a failed concurrent build leaves
  # an invalid index that if_not_exists would accept, so it is dropped first,
  # and validating a foreign key twice does nothing.
  def up
    remove_index :match_decisions, :claimed_by_id, if_exists: true, algorithm: :concurrently
    add_index :match_decisions, :claimed_by_id, algorithm: :concurrently, if_not_exists: true
    validate_foreign_key :match_decisions, column: :claimed_by_id
  end

  def down
    remove_index :match_decisions, :claimed_by_id, if_exists: true, algorithm: :concurrently
  end
end
