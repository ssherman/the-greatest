module Books
  # Where an old-site /v/grid/... or /v/table/... address goes. The legacy site
  # wrapped root, paging, the filter grammar, the curated collections, the rc
  # prefix, rankings and lists in one optional `scope "(/v/:view_type)"`; this
  # app has no view types, so the prefix is dropped and the rest kept. A few
  # shapes this app itself redirects (the-greatest-books, page/1, a collection's
  # the-greatest-books / the-greatest/books duplicates) go straight to their
  # final address so a crawler takes one hop, not two.
  #
  # The result goes through URI.parse in ActionDispatch's Redirect#serve, which
  # raises on characters a client may send raw (|, ", {). Anything outside the
  # RFC 3986 set is percent-encoded; existing %XX sequences are kept byte for
  # byte, so an already-encoded path is never decoded or encoded twice.
  class LegacyViewPath
    PREFIX = %r{\A/v/(?:grid|table)}
    PATH_UNSAFE = %r{[^A-Za-z0-9\-._~!$&'()*+,;=:@/%]|%(?![0-9A-Fa-f]{2})}n
    QUERY_UNSAFE = %r{[^A-Za-z0-9\-._~!$&'()*+,;=:@/%?]|%(?![0-9A-Fa-f]{2})}n

    def self.target(path:, query_string:)
      rest = path.sub(PREFIX, "").chomp("/")
      target = escape(final_path(rest), PATH_UNSAFE)
      query_string.present? ? "#{target}?#{escape(query_string, QUERY_UNSAFE)}" : target
    end

    def self.final_path(rest)
      return "/" if rest.empty? || rest == "/the-greatest-books" || rest == "/page/1"

      collections = Regexp.union(Collections::Registry.slugs(:books))
      match = rest.match(%r{\A/(#{collections})/(?:the-greatest-books|the-greatest/books)(/page/\d+)?\z})
      match ? "/#{match[1]}#{match[2]}" : rest
    end
    private_class_method :final_path

    def self.escape(string, unsafe)
      string.b.gsub(unsafe) { |char| format("%%%02X", char.ord) }
    end
    private_class_method :escape
  end
end
