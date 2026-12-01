# frozen_string_literal: true

module Services
  module Books
    module Titles
      # A one-off repair: about 2,570 books (in development on 2026-12-01) carry a subtitle their title already
      # ends with ("Whatever It Takes: Geoffrey Canada's Quest" / "Geoffrey
      # Canada's Quest"). The title keeps the words, so the subtitle is cleared.
      # A subtitle a person set or cleared, or a reader correction applied, is
      # left alone and counted. This is not a person's clear, so no ClearedField
      # row is written. A second run changes nothing.
      class ClearDuplicateSubtitles
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        CANDIDATES = "subtitle IS NOT NULL AND btrim(subtitle) <> ''"

        def self.call(dry_run: false) = new(dry_run).call

        def initialize(dry_run)
          @dry_run = dry_run
        end

        def call
          changes = []
          skipped = 0
          ::Books::Book.where(CANDIDATES).find_each do |book|
            next unless duplicated?(book)

            if protected?(book)
              skipped += 1
              next
            end

            if @dry_run
              changes << entry(book)
              next
            end

            # The batch may be seconds old in the job: decide again on the locked, reloaded row.
            ::Books::Book.transaction do
              book.lock!
              next unless duplicated?(book)

              if protected?(book)
                skipped += 1
                next
              end

              changes << entry(book)
              book.update!(subtitle: nil)
            end
          rescue ActiveRecord::RecordNotFound
            # Merged away between the batch load and the lock: nothing left to clear.
            next
          end
          Result.new(success?: true, data: {changes: changes, changed: changes.size, skipped_protected: skipped}, errors: [])
        end

        private

        def duplicated?(book) = book.subtitle.present? && Compare.subtitle_in_title?(book.title, book.subtitle)

        def protected?(book) = FactCheck::Protection.for(book).include?("subtitle")

        def entry(book) = {id: book.id, title: book.title, subtitle: book.subtitle}
      end
    end
  end
end
