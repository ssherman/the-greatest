# frozen_string_literal: true

module Services
  module Books
    module BuyLinks
      # Carries the legacy site's Bookshop.org EANs into BuyLink rows (design spec
      # 5.3). The legacy primary_bookshop_org_url ends in the EAN
      # (https://bookshop.org/a/<id>/<ean>); it is stored, normalised to an ISBN-13,
      # as the row's legacy_code. A row with no code of its own also takes it as
      # code, unchecked, so the link renders until the stock check has run. A
      # row's existing code, pin and hide are never touched, so the import can
      # re-run after each legacy sync and at launch without undoing anything.
      class LegacyBookshopImport
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        BATCH = 1000

        def self.call(dry_run:, scope: LegacyBooks::Book.where.not(primary_bookshop_org_url: [nil, ""]))
          new(dry_run: dry_run, scope: scope).call
        end

        def initialize(dry_run:, scope:)
          @dry_run = dry_run
          @scope = scope
        end

        def call
          counts = {imported: 0, skipped_missing_book: 0, skipped_bad_url: 0, unchanged: 0}

          each_slice do |slice|
            parsed = slice.map { |legacy| [legacy.id, ean_from(legacy.primary_bookshop_org_url)] }
            ids = parsed.map(&:first)
            existing = ::Books::Book.where(id: ids).pluck(:id).to_set
            rows = ::BuyLink.where(purchasable_type: "Books::Book", purchasable_id: ids, store: :bookshop_org)
              .index_by(&:purchasable_id)

            parsed.each do |book_id, ean|
              if ean.nil?
                counts[:skipped_bad_url] += 1
              elsif !existing.include?(book_id)
                counts[:skipped_missing_book] += 1
              else
                counts[import_row(rows[book_id], book_id, ean)] += 1
              end
            end
          end

          Result.new(success?: true, data: counts, errors: [])
        rescue => e
          Result.new(success?: false, data: nil, errors: [e.message])
        end

        private

        def each_slice(&block)
          if @scope.respond_to?(:in_batches)
            @scope.select(:id, :primary_bookshop_org_url).in_batches(of: BATCH) { |batch| yield batch.to_a }
          else
            @scope.each_slice(BATCH, &block)
          end
        end

        def ean_from(url)
          tail = url.to_s.strip.split("/").last
          ::Books::Isbn.normalize(tail)&.isbn13
        end

        # Returns :imported or :unchanged.
        def import_row(row, book_id, ean)
          row ||= ::BuyLink.new(purchasable_type: "Books::Book", purchasable_id: book_id, store: :bookshop_org)
          apply_ean(row, ean)

          return :unchanged unless row.new_record? || row.changed?

          row.save! unless @dry_run
          :imported
        rescue ActiveRecord::RecordNotUnique
          # The backfill (or another run) created this book's row between the
          # preload and this save. Re-find it and apply the same rules once.
          row = ::BuyLink.find_by!(purchasable_type: "Books::Book", purchasable_id: book_id, store: :bookshop_org)
          apply_ean(row, ean)
          return :unchanged unless row.changed?

          row.save!
          :imported
        end

        def apply_ean(row, ean)
          # A new legacy code on an unavailable row is a candidate the last check never
          # tried: make the row due again. It still does not render until a check finds
          # it stocked.
          row.checked_at = nil if row.unavailable? && row.legacy_code != ean && row.pinned_code.blank? && !row.hidden?
          row.legacy_code = ean
          # Only a row that has never been checked may take the legacy code as its
          # own. An unavailable row (code cleared by the stock check), a hidden row
          # or a pinned row keeps its state; refilling would resurrect the link.
          if row.code.blank? && row.unchecked? && row.pinned_code.blank? && !row.hidden?
            row.assign_attributes(code: ean, status: :unchecked, checked_at: nil)
          end
        end
      end
    end
  end
end
