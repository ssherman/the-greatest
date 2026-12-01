# frozen_string_literal: true

module Services
  module Books
    module Titles
      # A one-off repair: about 2,390 books carry a subtitle their title already
      # ends with ("Whatever It Takes: Geoffrey Canada's Quest" / "Geoffrey
      # Canada's Quest"). The title keeps the words, so the subtitle is cleared.
      # A subtitle a person set or cleared, or a reader correction applied, is
      # left alone and counted. This is not a person's clear, so no ClearedField
      # row is written. A second run changes nothing.
      class ClearDuplicateSubtitles
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        CANDIDATES = <<~SQL.squish
          subtitle IS NOT NULL AND btrim(subtitle) <> ''
          AND lower(title) LIKE '%' || lower(btrim(subtitle))
        SQL

        def self.call(dry_run: false) = new(dry_run).call

        def initialize(dry_run)
          @dry_run = dry_run
        end

        def call
          changes = []
          skipped = 0
          ::Books::Book.where(CANDIDATES).find_each do |book|
            next unless Compare.subtitle_in_title?(book.title, book.subtitle)

            if FactCheck::Protection.for(book).include?("subtitle")
              skipped += 1
              next
            end

            changes << {id: book.id, title: book.title, subtitle: book.subtitle}
            book.update!(subtitle: nil) unless @dry_run
          end
          Result.new(success?: true, data: {changes: changes, changed: changes.size, skipped_protected: skipped}, errors: [])
        end
      end
    end
  end
end
