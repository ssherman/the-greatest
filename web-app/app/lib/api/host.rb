# frozen_string_literal: true

# The canonical absolute origin for the current site. Every URL the API emits
# is built from here, never from request.host, which is only as trustworthy as
# nginx and config.hosts make it. config.domains is the same source
# config/routes.rb constrains on.
module Api
  module Host
    def self.base_url(domain = Current.domain)
      # :books is also ApplicationController#detect_current_domain's fallback.
      host = Rails.application.config.domains.fetch(domain || :books).split(",").first
      "https://#{host}"
    end

    # Whether a host is one of ours: a host config.domains names, or anything else under the
    # same registrable domain (www, new, an image or dev hostname). The suffix list turns each
    # configured host into that domain (dev.thegreatest.games into thegreatest.games); a host
    # the list cannot read, such as localhost, stands for itself. Pass a normalized host.
    def self.own?(host)
      host = host.to_s.downcase.delete_suffix(".")
      return false if host.empty?

      own_domains.any? { |domain| host == domain || host.end_with?(".#{domain}") }
    end

    def self.own_domains
      Rails.application.config.domains.values.flat_map { |value| value.to_s.split(",") }
        .map { |configured| configured.strip.downcase }.reject(&:empty?)
        .map { |configured| PublicSuffix.domain(configured) || configured }.uniq
    end
    private_class_method :own_domains
  end
end
