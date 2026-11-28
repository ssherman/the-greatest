# frozen_string_literal: true

# The one-line "Buy: Bookshop · Amazon" under a book card. Card lines use short
# store names so the line fits a two-column mobile grid.
class BuyLinks::CardLineComponent < ViewComponent::Base
  include BuyLinks::DisplayableLinks

  SHORT_NAMES = {"bookshop_org" => "Bookshop", "amazon" => "Amazon"}.freeze

  def initialize(purchasable:)
    @purchasable = purchasable
  end

  def render?
    Rails.configuration.x.buy_links.card_line_enabled && links.any?
  end

  private

  def short_name(link) = SHORT_NAMES.fetch(link.store)
end
