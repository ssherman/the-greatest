class AddReaderEmailToBooksGoodreadsImports < ActiveRecord::Migration[8.1]
  def change
    # The file's row count, known at the upload, so the progress bar has its
    # scale at once. rows_count is set only when parsing has finished, and the
    # run reads it as exactly that.
    add_column :books_goodreads_imports, :total_rows, :integer
    add_column :books_goodreads_imports, :email_when_done, :boolean, default: false, null: false
    # When the reader's one email about this import went out.
    add_column :books_goodreads_imports, :emailed_at, :datetime
  end
end
