class CreateHumanSetFields < ActiveRecord::Migration[8.1]
  def change
    create_table :human_set_fields do |t|
      t.references :settable, polymorphic: true, null: false, index: false
      t.string :field_name, null: false
      t.references :set_by, null: true, foreign_key: {to_table: :users, on_delete: :nullify}
      t.integer :set_via, null: false

      t.timestamps
    end

    add_index :human_set_fields, [:settable_type, :settable_id, :field_name],
      unique: true, name: "index_human_set_fields_on_settable_and_field_name"
  end
end
