class AddSourceToCorrections < ActiveRecord::Migration[8.1]
  def change
    add_column :corrections, :source, :integer, null: false, default: 0
    add_column :corrections, :source_queue, :string
  end
end
