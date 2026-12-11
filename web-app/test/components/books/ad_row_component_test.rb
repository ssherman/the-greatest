# frozen_string_literal: true

require "test_helper"

class Books::AdRowComponentTest < ViewComponent::TestCase
  def render_row(index, ads_page: true)
    Books::AdRowComponent.any_instance.stubs(:helpers).returns(stub(books_ads_page?: ads_page))
    render_inline(Books::AdRowComponent.new(index: index))
  end

  test "renders the ad row after the 60th book on an ad page" do
    render_row(59)

    assert_selector ".tg-ad-row ins.adsbygoogle[data-ad-slot]", count: 1
    assert_selector ".tg-ad-row[data-controller='books--ad-slot'][data-turbo-temporary]"
    assert_selector "ins.adsbygoogle[data-ad-client='ca-pub-2193700692946691']"
    assert_selector "ins.adsbygoogle[data-ad-format='horizontal'][data-full-width-responsive='false']"
  end

  test "renders nothing at other positions" do
    [0, 58, 60].each do |index|
      render_row(index)

      assert_no_selector ".tg-ad-row", visible: :all
    end
  end

  test "renders nothing on a page without ads" do
    render_row(59, ads_page: false)

    assert_no_selector ".tg-ad-row", visible: :all
  end

  test "renders nothing without a grid slot" do
    Rails.application.config.x.books_ads.stubs(:grid_slot).returns(nil)
    render_row(59)

    assert_no_selector ".tg-ad-row", visible: :all
  end
end
