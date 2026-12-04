# frozen_string_literal: true

require "test_helper"

class Books::ListAppearancesComponentTest < ViewComponent::TestCase
  def row(id:, name: "List #{id}", weight: 90, position: nil, source: nil, year: nil, yearly_award: false)
    list = Books::List.new(name: name, source: source, year_published: year, yearly_award: yearly_award)
    list.id = id
    item = ListItem.new(list: list, list_id: id, position: position)
    item.define_singleton_method(:weight) { weight }
    item
  end

  def render_rows(rows, counts = {})
    render_inline(Books::ListAppearancesComponent.new(listings: rows, item_counts: counts))
  end

  test "25 rows render without a details element" do
    render_rows((1..25).map { |i| row(id: i) })

    assert_selector "[data-testid='book-list-row']", count: 25
    assert_no_selector "details"
  end

  test "26 rows put the extra one behind details" do
    render_rows((1..26).map { |i| row(id: i) })

    assert_selector "[data-testid='book-list-row']", count: 26, visible: :all
    assert_selector "details summary", text: "Show all 26 lists"
    assert_selector "details [data-testid='book-list-row']", count: 1, visible: :all
    assert_selector "[data-testid='book-lists'] > .card-body > ul [data-testid='book-list-row']", count: 25
  end

  test "shows the weight badge and position of the list" do
    render_rows([row(id: 7, weight: 97, position: 20)], {7 => 100})

    assert_text "Weight 97%"
    assert_text "#20 of 100"
  end

  test "a nil weight shows no badge and a nil position no hash" do
    render_rows([row(id: 7, weight: nil, position: nil)], {7 => 100})

    assert_no_text "Weight"
    assert_no_text "#"
  end

  test "joins source and year" do
    render_rows([row(id: 1, source: "Le Monde", year: 1999)])

    assert_text "Le Monde · 1999"
  end

  test "renders no meta line without source or year" do
    render_rows([row(id: 1)])

    assert_no_selector "[data-testid='book-list-row'] p"
  end

  test "a yearly award shows Yearly Award in place of the year" do
    render_rows([row(id: 1, source: "Booker", year: 2001, yearly_award: true)])

    assert_text "Booker · Yearly Award"
    assert_no_text "2001"
  end

  test "list names link to the list without link-hover" do
    render_rows([row(id: 42, name: "Great List")])

    assert_selector "a.link[href='/lists/42']", text: "Great List"
    assert_no_selector "a.link-hover"
  end

  test "carries the card hooks and the weights link" do
    render_rows([row(id: 1, weight: 80)])

    assert_selector "#lists[data-testid='book-lists'].scroll-mt-24"
    assert_selector "[data-testid='book-list-row'][data-weight='80']"
    assert_selector "a[href='/rankings#list-weights']", text: "About weights"
    assert_text "Appears on 1 list"
  end

  test "empty listings render nothing" do
    render_rows([])

    assert_no_selector "#lists"
  end

  test "a position beyond the catalog count shows no total" do
    render_rows([row(id: 1, position: 30)], {1 => 8})

    assert_text "#30"
    assert_no_text "of 8"
  end

  test "a position within the count shows the total" do
    render_rows([row(id: 1, position: 3)], {1 => 8})

    assert_text "#3 of 8"
  end
end
