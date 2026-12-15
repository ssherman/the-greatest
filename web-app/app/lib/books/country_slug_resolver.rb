module Books
  # Resolves a country slug a visitor (or an old inbound link) used to the country they
  # should land on: a live country, or one the country cleanup merged away (-> its
  # survivor, per config/books/country_cleanup.yml). Returns nil for a deleted or unknown slug.
  class CountrySlugResolver
    def self.call(slug)
      new(slug).call
    end

    def initialize(slug)
      @slug = slug.to_s
    end

    def call
      live = Books::Country.find_by(slug: @slug)
      return live if live

      survivor = Services::Books::Countries::CleanupMap.load.survivor_slug(@slug)
      survivor && Books::Country.find_by(slug: survivor)
    end
  end
end
