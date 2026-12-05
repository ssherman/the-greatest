require "test_helper"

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
class HumanSetFieldTest < ActiveSupport::TestCase
  test "carry_over moves a row when the survivor holds the same value" do
    source = Books::Book.create!(title: "Krakatit", first_published_year: 1924)
    target = Books::Book.create!(title: "Krakatit", first_published_year: 1924)
    source.human_set_fields.create!(field_name: "first_published_year", set_via: :admin_ui)

    assert_equal 1, HumanSetField.carry_over(source: source, target: target)
    assert_equal ["first_published_year"], target.human_set_fields.pluck(:field_name)
  end

  test "carry_over leaves a row behind when the survivor's value differs" do
    source = Books::Book.create!(title: "Krakatit", first_published_year: 1924)
    target = Books::Book.create!(title: "Krakatit", first_published_year: 1925)
    source.human_set_fields.create!(field_name: "first_published_year", set_via: :admin_ui)

    assert_equal 0, HumanSetField.carry_over(source: source, target: target)
    assert_empty target.human_set_fields
    assert_equal 1, source.human_set_fields.count
  end

  test "carry_over leaves a row behind when the survivor has its own row for the field" do
    source = Books::Book.create!(title: "Krakatit", first_published_year: 1924)
    target = Books::Book.create!(title: "Krakatit", first_published_year: 1924)
    source.human_set_fields.create!(field_name: "first_published_year", set_via: :admin_ui)
    target.human_set_fields.create!(field_name: "first_published_year", set_via: :api)

    assert_equal 0, HumanSetField.carry_over(source: source, target: target)
    assert_equal ["api"], target.human_set_fields.map(&:set_via)
  end
end
