class AddActivateAfterAuditToLists < ActiveRecord::Migration[8.1]
  def change
    add_column :lists, :activate_after_audit, :boolean, default: false, null: false
  end
end
