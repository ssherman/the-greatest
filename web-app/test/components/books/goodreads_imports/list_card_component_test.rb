# frozen_string_literal: true

require "test_helper"

class Books::GoodreadsImports::ListCardComponentTest < ViewComponent::TestCase
  def card(books:, added:, new: false)
    list = ::Books::UserList.create!(user: users(:regular_user), list_type: :custom, name: "Card #{books} #{added}")
    count = Services::Books::GoodreadsImports::ImportSummary::ListCount.new(list: list, books: books, added: added, new: new)
    render_inline(Books::GoodreadsImports::ListCardComponent.new(count: count))
  end

  test "says how many books are new only when some were there already" do
    assert_equal ["439 books, 26 new", "439 books", "1 book", "1,200 books"],
      [[439, 26], [439, 439], [1, 0], [1200, 0]].map { |books, added| card(books: books, added: added).css("p").text }
  end

  test "marks a list the import made" do
    assert_equal [1, 0], [true, false].map { |new| card(books: new ? 2 : 3, added: 2, new: new).css(".badge").size }
  end
end
