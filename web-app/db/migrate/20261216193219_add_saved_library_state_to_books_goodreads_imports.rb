class AddSavedLibraryStateToBooksGoodreadsImports < ActiveRecord::Migration[8.1]
  def change
    # Custom shelf key => {"id" => list id, "created" => true|false}: the list a
    # shelf of this import was given, so saving in pieces finds it again.
    add_column :books_goodreads_imports, :shelf_lists, :jsonb, default: {}, null: false
    # The last item of the lists put in shelf order (part 2, FinishLibrary).
    add_column :books_goodreads_imports, :ordered_item_id, :bigint
  end
end
