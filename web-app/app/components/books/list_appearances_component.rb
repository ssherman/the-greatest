# frozen_string_literal: true

# The "Appears on N lists" card: lists heaviest first, the first VISIBLE always
# shown and the rest in a native <details> (no JavaScript: the page is edge-cached).
class Books::ListAppearancesComponent < ViewComponent::Base
  VISIBLE = 25

  def initialize(listings:, item_counts:)
    @listings = listings
    @item_counts = item_counts
  end

  def render?
    @listings.any?
  end

  private

  def shown
    @listings.first(VISIBLE)
  end

  def hidden
    @listings.drop(VISIBLE)
  end

  def item_count(listing)
    @item_counts[listing.list_id]
  end
end
