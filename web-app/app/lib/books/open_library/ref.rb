# frozen_string_literal: true

module Books
  module OpenLibrary
    # What a key, a path or an openlibrary.org URL points at. `kind` is :work,
    # :edition, :author or :isbn; `key` is the upcased OL key, or the ISBN as
    # written for :isbn.
    Ref = Data.define(:kind, :key)

    # Reopened rather than given a Data.define block: a constant written in a
    # block would land in OpenLibrary, not in Ref.
    class Ref
      class Invalid < StandardError; end

      HOSTS = %w[openlibrary.org www.openlibrary.org].freeze
      KEY = /\AOL\d+[WMA]\z/i
      KINDS = {"W" => :work, "M" => :edition, "A" => :author}.freeze
      SEGMENTS = {work: "works", edition: "books", author: "authors"}.freeze
      # What an agent should send. parse also reads paths and isbn links, but the
      # admin tools that take a ref refuse an isbn link, so the message leaves it out.
      ACCEPTED = "expected an Open Library work, edition or author key (for example OL45804W, " \
        "OL7353617M or OL23919A), or that record's openlibrary.org URL"

      class << self
        def parse(text)
          # scrub first: strip and the matches below raise on invalid UTF-8.
          text = text.to_s.scrub.strip
          from_key(text) || from_path(path_of(text)) || raise(Invalid, ACCEPTED)
        end

        # Pass a URI's normalized_host, so an encoded or ideographic dot reads as a dot.
        def host?(host)
          HOSTS.include?(host.to_s.downcase.delete_suffix("."))
        end

        def url(kind, key)
          "https://openlibrary.org/#{SEGMENTS.fetch(kind)}/#{key}"
        end

        private

        def from_key(text)
          return unless KEY.match?(text)

          key = text.upcase
          new(kind: KINDS.fetch(key[-1]), key: key)
        end

        # A leading slash is cut by hand: a URI parser would read "//host/..."
        # as naming a host, and that host would go unchecked.
        def path_of(text)
          return text[/\A[^?#]*/] if text.start_with?("/")

          uri = Addressable::URI.parse(text)
          uri.path if %w[http https].include?(uri.scheme&.downcase) && host?(uri.normalized_host)
        rescue Addressable::URI::InvalidURIError
          nil
        end

        # Only the first two segments matter; what follows is a title slug or a
        # sub-resource such as editions.json.
        def from_path(path)
          _, segment, value = path.to_s.split("/")
          value = value.to_s.sub(/\.[^.]*\z/, "")
          return if value.empty?
          return new(kind: :isbn, key: value) if segment == "isbn"

          ref = from_key(value)
          ref if ref && SEGMENTS[ref.kind] == segment
        end
      end

      def url
        self.class.url(kind, key) unless kind == :isbn
      end
    end
  end
end
