class AddListOrdersToBooksGoodreadsImports < ActiveRecord::Migration[8.1]
  def change
    # List id => the list's manually_ordered flag at the moment this import first
    # put an item on it (WriteLibrary). FinishLibrary reads it to tell the
    # member rearranging the list from the import's own work; empty again once
    # the import has finished.
    add_column :books_goodreads_imports, :list_orders, :jsonb, default: {}, null: false
  end
end
