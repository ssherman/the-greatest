# frozen_string_literal: true

require "test_helper"

class Books::YearListAppearancesComponentTest < ViewComponent::TestCase
  def row(id:, year:, weight: 40)
    list = Books::List.new(name: "List #{id}")
    list.id = id
    item = ListItem.new(list: list, list_id: id, position: 1)
    item.define_singleton_method(:year) { year }
    item.define_singleton_method(:weight) { weight }
    item
  end

  test "groups by year with a heading linking to the year page" do
    render_inline(Books::YearListAppearancesComponent.new(
      listings: [row(id: 1, year: 2025), row(id: 2, year: 2025), row(id: 3, year: 2024)], item_counts: {}
    ))

    assert_selector "a[href='/rankings/years/2025']", text: "2 year-end lists for 2025"
    assert_selector "a[href='/rankings/years/2024']", text: "1 year-end list for 2024"
    assert_selector "[data-testid='book-list-row']", count: 3
  end

  test "renders nothing for an empty array" do
    render_inline(Books::YearListAppearancesComponent.new(listings: [], item_counts: {}))

    assert_no_selector "[data-testid='book-year-lists']"
  end

  test "rows past 25 go behind details" do
    render_inline(Books::YearListAppearancesComponent.new(
      listings: (1..26).map { |i| row(id: i, year: 2025) }, item_counts: {}
    ))

    assert_selector "details [data-testid='book-list-row']", count: 1, visible: :all
  end
end
