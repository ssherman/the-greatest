class CreateBooksMergeSnapshots < ActiveRecord::Migration[8.1]
  def change
    create_table :books_merge_snapshots do |t|
      t.string :item_type, null: false
      t.bigint :source_id, null: false
      t.bigint :target_id, null: false
      t.jsonb :before, null: false, default: {}
      t.jsonb :after, null: false, default: {}
      t.jsonb :added, null: false, default: {}
      t.bigint :affected_ranking_configuration_ids, array: true, null: false, default: []
      t.references :merged_by, foreign_key: {to_table: :users, on_delete: :nullify}
      t.integer :merged_via
      t.datetime :undone_at
      t.references :undone_by, foreign_key: {to_table: :users, on_delete: :nullify}
      t.text :undo_note
      t.jsonb :undo_report

      t.timestamps
    end

    add_index :books_merge_snapshots, [:item_type, :source_id], unique: true, where: "undone_at IS NULL", name: "index_books_merge_snapshots_live_source"
    add_index :books_merge_snapshots, [:item_type, :target_id]
    add_index :books_merge_snapshots, :created_at
  end
end
