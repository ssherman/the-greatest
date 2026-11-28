# frozen_string_literal: true

# Shared by the buy box and the card line. Both render on pages that list many
# books, so reading purchasable.buy_links without a preload is an N+1. In test
# that raises, so a query missing the preload fails its own page's test; outside
# test it loads the rows and logs, because a slow card beats a broken page.
module BuyLinks::DisplayableLinks
  private

  def links
    @links ||= begin
      guard_preloaded!
      BuyLink.for_display(@purchasable.buy_links)
    end
  end

  def guard_preloaded!
    return if @purchasable.association(:buy_links).loaded?

    raise ArgumentError, "buy_links not preloaded" if Rails.env.test?

    Rails.logger.warn("buy_links not preloaded for #{@purchasable.class.name}##{@purchasable.id}")
  end

  def link_attributes
    {target: "_blank", rel: "sponsored noopener"}
  end

  # The visible text is a bare store name ("Amazon"), which says nothing out of
  # context in a screen reader's links list, so each link names the book and the new tab.
  def link_label(link)
    "Buy #{@purchasable.title} at #{link.display_name} (opens in a new tab)"
  end
end
