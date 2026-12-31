# frozen_string_literal: true

module Books
  module OpenLibrary
    # A list answer with what a bare Array would lose: `total` counts every
    # match, not just the records on this page, and `source_version` is the
    # envelope's, the same symbol-keyed Hash as Work#source_version.
    Listing = Data.define(:records, :total, :source_version)
  end
end
