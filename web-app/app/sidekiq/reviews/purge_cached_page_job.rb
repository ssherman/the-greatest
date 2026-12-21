module Reviews
  # Drops one page from Cloudflare's cache after its reviews change.
  #
  # Enqueued EXPLICITLY by each write path -- never from a model callback. An
  # after_commit making an external HTTP call is a side effect its callers
  # cannot see, and would fire from rake tasks, importers and any test that
  # creates a review.
  #
  # Only the canonical /book/:slug is purged. Copies under
  # /rc/:ranking_configuration_id/book/:slug stay cached until they expire --
  # a deliberate trade against enumerating every ranking configuration.
  class PurgeCachedPageJob
    include Sidekiq::Job

    # Reviewable types that have a public, cached page worth purging, mapped to the
    # domain whose cache holds that page. The ONE source of truth for "is this type
    # purgeable" -- canonical_urls dispatches on the domain this hash resolved rather
    # than re-checking reviewable_type itself, so a second entry added here without a
    # matching branch in canonical_urls raises loudly (caught by any test that exercises
    # it) instead of silently resolving a domain and then returning nothing forever.
    PURGEABLE = {"Books::Book" => :books}.freeze

    def perform(reviewable_type, reviewable_id)
      domain = PURGEABLE[reviewable_type]
      return if domain.nil?

      # Cloudflare::Configuration#initialize RAISES when this is blank, which is
      # every development machine and CI. Check before constructing anything.
      return if ENV["CLOUDFLARE_CACHE_PURGE_TOKEN"].blank?

      urls = canonical_urls(domain, reviewable_id)
      return if urls.empty?

      result = Cloudflare::PurgeService.new.purge_urls(domain, urls)
      Rails.logger.info "Reviews::PurgeCachedPageJob purged #{urls.join(", ")}: #{result[:success]}"
      result
    end

    private

    # One URL per host: config.domains values may hold a comma-separated list (see
    # DomainConstraint), and each host caches its own copy of the page.
    def canonical_urls(domain, reviewable_id)
      case domain
      when :books
        book = ::Books::Book.find_by(id: reviewable_id)
        return [] if book.nil? || book.slug.blank?

        Rails.application.config.domains[:books].to_s.split(",").reject(&:blank?)
          .map { |host| "https://#{host}/book/#{book.slug}" }
      else
        raise ArgumentError, "Reviews::PurgeCachedPageJob: no canonical_urls branch for domain #{domain.inspect}"
      end
    end
  end
end
