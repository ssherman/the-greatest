class AddWaitingStateToBooksGoodreadsImports < ActiveRecord::Migration[8.1]
  # The partial index is built CONCURRENTLY, which cannot run inside a
  # transaction. The columns with constant defaults are metadata-only changes
  # in Postgres, so the ~510,000-row rows table is not rewritten.
  disable_ddl_transaction!

  def up
    add_column :books_goodreads_editions, :lookup_requested_at, :datetime
    add_column :books_goodreads_editions, :lookup_after, :datetime
    add_column :books_goodreads_import_rows, :lookup_failures, :integer, default: 0, null: false
    add_column :books_goodreads_import_rows, :match_failures, :integer, default: 0, null: false
    add_column :books_goodreads_import_rows, :retry_at, :datetime
    add_column :books_goodreads_imports, :run_failures, :integer, default: 0, null: false
    add_column :books_goodreads_imports, :retry_at, :datetime
    add_column :books_goodreads_imports, :lookups, :integer, default: 0, null: false

    # Editions already waiting at deploy count as asked for: their wait has
    # run since their last touch, and waiting_too_long now reads this column.
    execute "UPDATE books_goodreads_editions SET lookup_requested_at = updated_at WHERE verification = 1"

    add_index :books_goodreads_editions, :lookup_requested_at, where: "verification = 1",
      name: "index_books_goodreads_editions_on_lookup_requested_at_pending",
      algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :books_goodreads_editions, name: "index_books_goodreads_editions_on_lookup_requested_at_pending",
      algorithm: :concurrently, if_exists: true
    remove_column :books_goodreads_imports, :lookups
    remove_column :books_goodreads_imports, :retry_at
    remove_column :books_goodreads_imports, :run_failures
    remove_column :books_goodreads_import_rows, :retry_at
    remove_column :books_goodreads_import_rows, :match_failures
    remove_column :books_goodreads_import_rows, :lookup_failures
    remove_column :books_goodreads_editions, :lookup_after
    remove_column :books_goodreads_editions, :lookup_requested_at
  end
end
