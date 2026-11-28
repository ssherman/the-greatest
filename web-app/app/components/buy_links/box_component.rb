# frozen_string_literal: true

# The "Buy this book" box on the book page. Plain links only: the page is
# edge-cached, so nothing here may depend on the visitor.
class BuyLinks::BoxComponent < ViewComponent::Base
  include BuyLinks::DisplayableLinks

  def initialize(purchasable:)
    @purchasable = purchasable
  end

  def render? = links.any?
end
