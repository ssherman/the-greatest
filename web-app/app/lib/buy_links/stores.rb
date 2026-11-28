module BuyLinks
  # Registry of stores a BuyLink can point at, keyed by the BuyLink.store enum name.
  module Stores
    REGISTRY = {
      "amazon" => "BuyLinks::Stores::Amazon",
      "bookshop_org" => "BuyLinks::Stores::BookshopOrg"
    }.freeze

    # Raises KeyError for an unknown store.
    def self.for(store)
      REGISTRY.fetch(store.to_s).constantize
    end
  end
end
