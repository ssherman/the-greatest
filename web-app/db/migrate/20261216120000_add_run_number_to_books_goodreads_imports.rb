class AddRunNumberToBooksGoodreadsImports < ActiveRecord::Migration[8.1]
  # A constant default is a metadata-only change in Postgres. Guarded like the
  # waiting-state migration, so a run that fails part way can be retried.
  def up
    add_column :books_goodreads_imports, :run_number, :integer, default: 0, null: false, if_not_exists: true
  end

  def down
    remove_column :books_goodreads_imports, :run_number, if_exists: true
  end
end
