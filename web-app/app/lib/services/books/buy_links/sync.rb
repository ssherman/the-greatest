# frozen_string_literal: true

module Services
  module Books
    module BuyLinks
      # Brings a book's BuyLink rows in line with its editions after an Amazon
      # enrichment run (design spec 5.2 and 5.4).
      #
      # The Amazon row follows the picked buy edition. The Bookshop.org row has no
      # code of its own to derive here: it points at the same edition, so when the
      # Amazon code changes it is marked due (checked_at nil) for the scheduled
      # Bookshop.org check. A pinned or hidden row is an admin decision and is
      # never rewritten; legacy_code and code on the Bookshop.org row are never
      # cleared here.
      class Sync
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        def self.call(book:, fresh_edition_ids: [])
          new(book: book, fresh_edition_ids: fresh_edition_ids).call
        end

        def initialize(book:, fresh_edition_ids: [])
          @book = book
          @fresh_edition_ids = fresh_edition_ids
        end

        def call
          edition = ::Books::BuyEditionQuery.new(book: @book, fresh_edition_ids: @fresh_edition_ids).call

          # One transaction: a failed Bookshop.org save must not leave the Amazon row
          # re-picked without the recheck that follows it.
          amazon = bookshop = nil
          ActiveRecord::Base.transaction do
            amazon, amazon_changed = sync_amazon(edition)
            bookshop = sync_bookshop(amazon_changed)
          end

          Result.new(success?: true, data: {amazon: amazon, bookshop: bookshop}, errors: [])
        rescue => e
          Result.new(success?: false, data: nil, errors: ["#{e.class}: #{e.message}"])
        end

        private

        # Returns [row, whether the code changed].
        def sync_amazon(edition)
          row = @book.buy_links.find_or_initialize_by(store: :amazon)
          return [row, false] if frozen_by_admin?(row)

          previous_code = row.code
          was_new = row.new_record?

          if edition
            row.assign_attributes(code: ::Books::BuyEditionQuery.asin_for(edition), variantable: edition, status: :available)
          else
            row.assign_attributes(code: nil, variantable: nil, status: :unavailable)
          end
          row.checked_at = Time.current
          row.save!

          [row, was_new || row.code != previous_code]
        end

        def sync_bookshop(amazon_changed)
          row = @book.buy_links.find_or_initialize_by(store: :bookshop_org)
          return row if frozen_by_admin?(row)

          if row.new_record? || amazon_changed
            row.checked_at = nil
            row.save!
          end
          row
        end

        def frozen_by_admin?(row)
          row.persisted? && (row.pinned_code.present? || row.hidden?)
        end
      end
    end
  end
end
