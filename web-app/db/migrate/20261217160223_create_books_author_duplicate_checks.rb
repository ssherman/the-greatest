class CreateBooksAuthorDuplicateChecks < ActiveRecord::Migration[8.1]
  def change
    create_table :books_author_duplicate_checks do |t|
      t.references :author, null: false, index: {unique: true}, foreign_key: {to_table: :books_authors, on_delete: :cascade}
      t.string :latin_key
      t.bigint :seen_book_keys, array: true, default: [], null: false
      t.bigint :seen_author_ids, array: true, default: [], null: false
      t.integer :books_count, default: 0, null: false
      t.integer :pairs_raised, default: 0, null: false
      t.jsonb :low_confidence, default: [], null: false
      t.references :ai_chat, foreign_key: {on_delete: :nullify}
      t.datetime :checked_at
      t.datetime :attempted_at
      t.datetime :latin_asked_at
      t.timestamps
    end
  end
end
