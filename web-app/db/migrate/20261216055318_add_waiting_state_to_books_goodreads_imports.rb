class AddWaitingStateToBooksGoodreadsImports < ActiveRecord::Migration[8.1]
  # The partial index is built CONCURRENTLY, which cannot run inside a
  # transaction, so each statement commits on its own. A run that fails
  # part way leaves its columns behind and is retried from the top, so every
  # step is guarded. Columns with constant defaults are metadata-only changes
  # in Postgres, so the ~510,000-row rows table is not rewritten.
  disable_ddl_transaction!

  def up
    add_column :books_goodreads_editions, :lookup_requested_at, :datetime, if_not_exists: true
    add_column :books_goodreads_editions, :lookup_after, :datetime, if_not_exists: true
    add_column :books_goodreads_import_rows, :lookup_failures, :integer, default: 0, null: false, if_not_exists: true
    add_column :books_goodreads_import_rows, :match_failures, :integer, default: 0, null: false, if_not_exists: true
    add_column :books_goodreads_import_rows, :retry_at, :datetime, if_not_exists: true
    add_column :books_goodreads_imports, :run_failures, :integer, default: 0, null: false, if_not_exists: true
    add_column :books_goodreads_imports, :retry_at, :datetime, if_not_exists: true
    add_column :books_goodreads_imports, :lookups, :integer, default: 0, null: false, if_not_exists: true

    # Editions already waiting at deploy count as asked for: their wait has
    # run since their last touch, and waiting_too_long now reads this column.
    execute "UPDATE books_goodreads_editions SET lookup_requested_at = updated_at WHERE verification = 1 AND lookup_requested_at IS NULL"

    add_index :books_goodreads_editions, :lookup_requested_at, where: "verification = 1",
      name: "index_books_goodreads_editions_on_lookup_requested_at_pending",
      algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :books_goodreads_editions, name: "index_books_goodreads_editions_on_lookup_requested_at_pending",
      algorithm: :concurrently, if_exists: true
    remove_column :books_goodreads_imports, :lookups, if_exists: true
    remove_column :books_goodreads_imports, :retry_at, if_exists: true
    remove_column :books_goodreads_imports, :run_failures, if_exists: true
    remove_column :books_goodreads_import_rows, :retry_at, if_exists: true
    remove_column :books_goodreads_import_rows, :match_failures, if_exists: true
    remove_column :books_goodreads_import_rows, :lookup_failures, if_exists: true
    remove_column :books_goodreads_editions, :lookup_after, if_exists: true
    remove_column :books_goodreads_editions, :lookup_requested_at, if_exists: true
  end
end
