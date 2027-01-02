# frozen_string_literal: true

require "test_helper"

class Books::Profiles::CanonProgressCardComponentTest < ViewComponent::TestCase
  Data = Services::Books::Profiles::CanonProgress::Data
  Tier = Services::Books::Profiles::CanonProgress::Tier

  test "renders one row per tier with a progress bar at the count" do
    render_inline component(progress(tier(100, 91, 97), tier(250, 171, 96), tier(500, 203, 94)))

    assert_selector "[data-testid='profile-canon-progress'] [data-testid='canon-tier']", count: 3
    assert_selector "[data-testid='canon-tier'] progress[value='171'][max='250']"
  end

  test "a complete tier shows the badge instead of the percentile" do
    render_inline component(progress(tier(100, 100, 99), tier(250, 171, 96)))

    assert_selector "[data-testid='canon-tier-complete']", count: 1
    assert_selector "[data-testid='canon-tier-percentile']", count: 1
  end

  test "a tier without a percentile renders no percentile line" do
    render_inline component(progress(tier(100, 3, nil)))

    assert_selector "[data-testid='canon-tier']", count: 1
    assert_no_selector "[data-testid='canon-tier-percentile']"
  end

  test "a four-digit tier reads with a comma while the bar keeps plain numbers" do
    render_inline component(progress(tier(1000, 1000, 99)))

    row = page.find("[data-testid='canon-tier']")
    assert_includes row.text, "Top 1,000"
    assert_includes row.text, "1,000 of 1,000"
    assert_selector "progress[max='1000'][value='1000'][aria-label='Top 1,000: 1,000 of 1,000 read']"
  end

  test "nil progress renders nothing for either audience" do
    refute Books::Profiles::CanonProgressCardComponent.new(progress: nil, audience: :owner).render?
    refute Books::Profiles::CanonProgressCardComponent.new(progress: nil, audience: :public).render?
  end

  test "the owner with nothing read sees zeroed bars and a link to the ranking" do
    render_inline component(progress(tier(100, 0, nil), tier(250, 0, nil)))

    assert_selector "[data-testid='canon-tier'] progress[value='0']", count: 2
    assert_selector "[data-testid='profile-canon-progress'] a[href='#{books_root_path}']"
  end

  test "a reader with something read gets no prompt link" do
    render_inline component(progress(tier(100, 1, nil)))

    assert_no_selector "[data-testid='profile-canon-progress'] a[href='#{books_root_path}']"
  end

  test "the public audience with nothing read renders nothing" do
    refute component(progress(tier(100, 0, nil)), audience: :public).render?
    assert component(progress(tier(100, 1, nil)), audience: :public).render?
  end

  private

  def component(progress, audience: :owner)
    Books::Profiles::CanonProgressCardComponent.new(progress: progress, audience: audience)
  end

  def progress(*tiers)
    Data.new(tiers: tiers)
  end

  def tier(size, read, percentile)
    Tier.new(size: size, read: read, percentile: percentile)
  end

  def books_root_path
    Rails.application.routes.url_helpers.books_root_path
  end
end
