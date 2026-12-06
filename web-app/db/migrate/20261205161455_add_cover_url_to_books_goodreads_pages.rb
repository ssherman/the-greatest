class AddCoverUrlToBooksGoodreadsPages < ActiveRecord::Migration[8.1]
  def change
    add_column :books_goodreads_pages, :cover_url, :string
  end
end
