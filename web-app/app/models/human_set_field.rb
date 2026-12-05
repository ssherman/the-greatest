# A field a person set to a value on purpose through the admin UI or the admin
# API. The fact-check queue treats a row as "do not overwrite this", so an agent
# cannot undo a person's edit. One row per record and field; blanking the field
# deletes the row (the clear is recorded in ClearedField instead).
# == Schema Information
#
# Table name: human_set_fields
#
#  id            :bigint           not null, primary key
#  field_name    :string           not null
#  set_via       :integer          not null
#  settable_type :string           not null
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#  set_by_id     :bigint
#  settable_id   :bigint           not null
#
# Indexes
#
#  index_human_set_fields_on_set_by_id                (set_by_id)
#  index_human_set_fields_on_settable_and_field_name  (settable_type,settable_id,field_name) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (set_by_id => users.id) ON DELETE => nullify
#
class HumanSetField < ApplicationRecord
  SETTABLE = {
    "Books::Book" => %w[title subtitle first_published_year original_language_id]
  }.freeze

  enum :set_via, {admin_ui: 0, api: 1}

  belongs_to :settable, polymorphic: true
  belongs_to :set_by, class_name: "User", optional: true

  validates :field_name, presence: true, uniqueness: {scope: [:settable_type, :settable_id]}
  validates :set_via, presence: true

  # Moves source's rows to target for a merge: a row follows only when target
  # holds the same value for that field and has no row for it; any other row is
  # left behind for the source's dependent: :delete_all. Returns the count moved.
  def self.carry_over(source:, target:)
    taken = target.human_set_fields.pluck(:field_name)
    moved = 0
    source.human_set_fields.each do |row|
      next if taken.include?(row.field_name) || target.public_send(row.field_name) != source.public_send(row.field_name)

      row.update!(settable: target)
      taken << row.field_name
      moved += 1
    end
    moved
  end
end
