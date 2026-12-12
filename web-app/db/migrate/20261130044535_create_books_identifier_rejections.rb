class CreateBooksIdentifierRejections < ActiveRecord::Migration[8.1]
  def change
    create_table :books_identifier_rejections do |t|
      t.references :book, null: false, foreign_key: {to_table: :books_books}
      t.integer :family, null: false
      t.string :value, null: false
      t.text :note, null: false
      t.references :rejected_by, null: false, foreign_key: {to_table: :users}
      t.jsonb :removed_rows, null: false, default: []

      t.timestamps
    end

    add_index :books_identifier_rejections, [:book_id, :family, :value], unique: true
  end
end
