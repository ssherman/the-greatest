# frozen_string_literal: true

module Api
  module V1
    # Every authenticated API endpoint inherits from here. ActionController::API:
    # no session, no cookies, no CSRF, no allow_browser (which would 406 curl).
    #
    # before_action order is load-bearing and follows include order:
    #   1. set_current_domain   (CurrentDomain)      -- Current.domain from the host
    #   2. prevent_caching      (Cacheable)          -- private, no-store on EVERY response
    #   3. authenticate!        (Api::Authentication)
    #   4. enforce_rate_limit!  (Api::RateLimited)
    #   5. require_scope!
    class BaseController < ActionController::API
      include CurrentDomain
      include Cacheable
      include VisitorIp
      include ::Api::ErrorRendering

      before_action :prevent_caching

      include ::Api::Authentication
      include ::Api::RateLimited

      class_attribute :required_scope, instance_writer: false
      class_attribute :action_scopes, instance_writer: false

      # A controller whose actions need different scopes maps each action to
      # one. An action missing from the map fails closed, like no declaration.
      def self.require_scopes(map) = self.action_scopes = map.transform_keys(&:to_s).freeze

      before_action :require_scope!

      def self.require_scope(scope) = self.required_scope = scope

      private

      # A free-text query parameter, stripped. nil when it is absent and not
      # required; otherwise the String, or ::Api::Page::InvalidParameter (a 400)
      # naming the parameter. Every endpoint that takes text bounds it the same way
      # (array, hash and null-byte values are refused too).
      def text_param!(name, required:, max_length:, min_length: 1)
        raw = params[name]
        # `q[]=war` arrives as an Array and `q[a]=war` as Parameters: neither is
        # a text value, and to_s would turn it into one.
        raise ::Api::Page::InvalidParameter, "#{name} must be a single value" unless raw.nil? || raw.is_a?(String)
        # Postgres and the search clients refuse a NUL; left alone it surfaces
        # as an ArgumentError (a 500) deep in a query.
        raise ::Api::Page::InvalidParameter, "#{name} must not contain a null byte" if raw&.include?("\u0000")

        text = raw.to_s.strip
        if text.blank?
          raise ::Api::Page::InvalidParameter, "#{name} is required" if required
          raise ::Api::Page::InvalidParameter, "#{name} must not be blank" unless raw.nil?

          return nil
        end
        raise ::Api::Page::InvalidParameter, "#{name} must be at least #{min_length} characters" if text.length < min_length
        raise ::Api::Page::InvalidParameter, "#{name} must be at most #{max_length} characters" if text.length > max_length

        text
      end

      # An absent param is nil; a value in `allowed` comes back as a String; any
      # other value is ::Api::Page::InvalidParameter (a 400).
      def enum_param!(name, allowed)
        value = params[name]
        return nil if value.nil?
        return value.to_s if allowed.include?(value.to_s)

        raise ::Api::Page::InvalidParameter, "#{name} must be one of #{allowed.join(", ")}"
      end

      def require_scope!
        scope = action_scopes ? action_scopes[action_name] : required_scope
        raise "#{self.class.name} declares no required scope for #{action_name}" if scope.nil?
        return if current_principal.scope?(scope)
        # Signing in is what a guest is missing, whatever the scope.
        return require_reader! if current_principal.guest?

        render_problem(
          ::Api::Problem.new(:insufficient_scope, detail: "This endpoint requires the #{scope} scope."),
          www_authenticate: %(Bearer error="insufficient_scope", scope="#{scope}")
        )
      end

      # For what only makes sense for a signed-in reader but asks for a scope an
      # app guest holds. Every caller except a guest has a user.
      def require_reader!
        return if current_principal.user

        render_problem(::Api::Problem.new(:sign_in_required, detail: "Sign in to use this."))
      end

      # Paginates a relation (or nil, when there is nothing to read from) and
      # renders the collection envelope. The block receives the page's rows as
      # an Array and returns their hashes, so a controller can batch per-page
      # lookups (counts, ranks) before mapping. Page params are validated even
      # when the relation is nil so a bad page is always a 400 -- the COUNT is
      # cheap and runs regardless, but a page beyond total_pages skips the
      # offset query entirely rather than asking Postgres to run and discard it.
      #
      # count(:all), not count: a relation carrying a custom select (a book's
      # listings ride their weight along) would otherwise be counted as
      # COUNT(<select list>), which Postgres rejects. It is what Pagy does too.
      #
      # `meta` is merged into the page's own meta members (a filtered list adds its
      # `filters`); `query` is what links.* carry beyond page and per_page.
      def render_page(relation, path:, query: {}, meta: {})
        page = ::Api::Page.from_params(params, total_count: relation&.count(:all) || 0)
        rows = (relation && page.page <= page.total_pages) ? relation.offset(page.offset).limit(page.per_page).to_a : []

        render json: {
          data: yield(rows),
          meta: page.meta.merge(meta),
          links: page.links("#{::Api::Host.base_url}#{path}", query: query)
        }
      end

      # One row at a time, for collections with no per-page lookups. The block
      # turns one row into its hash.
      def render_ranked_page(relation, path:, query: {}, meta: {}, &row)
        render_page(relation, path:, query:, meta:) { |rows| rows.map(&row) }
      end
    end
  end
end
