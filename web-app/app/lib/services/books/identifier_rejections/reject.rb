# frozen_string_literal: true

module Services
  module Books
    module IdentifierRejections
      # Removes an identifier from a book or any of its editions for good: records
      # (or extends) the book's rejection for the identifier's key, then deletes
      # every row of that identity the book and its editions hold, whatever
      # spelling it is stored in. Stored values are not normalised, so rows are
      # selected by identifier type and matched through Key, not by value.
      #
      # data: {rejection:, removed:}, `removed` being the rejection's removed_rows
      # shape, and `rows` the destroyed Identifier records with their holders
      # loaded (still readable). data: {code: :not_found} when the identifier is
      # not the book's or one of its editions'.
      class Reject
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        BUY_LINK_FAMILIES = %w[isbn ean13 asin].freeze

        def self.call(book:, identifier:, note:, user:)
          new(book: book, identifier: identifier, note: note, user: user).call
        end

        def initialize(book:, identifier:, note:, user:)
          @book = book
          @identifier = identifier
          @note = note
          @user = user
        end

        def call
          key = held? ? Key.call(@identifier.identifier_type, @identifier.value) : nil
          return not_found unless key

          family, value = key
          removed = rows = nil
          rejection = nil
          ::Books::IdentifierRejection.transaction do
            rows = matching_rows(family, key)
            # Loaded now: a destroyed row is frozen and cannot load its holder.
            ::ActiveRecord::Associations::Preloader.new(records: rows, associations: :identifiable).call
            removed = rows.map { |row| snapshot(row) }
            rejection = record(family, value, removed)
            rows.each(&:destroy!)
          end

          ::Books::IdentifierRejectionBuyLinksJob.perform_async(@book.id) if BUY_LINK_FAMILIES.include?(family)
          Result.new(success?: true, data: {rejection: rejection, removed: removed, rows: rows}, errors: [])
        end

        private

        def held?
          holder = @identifier.identifiable
          holder == @book || (holder.is_a?(::Books::Edition) && holder.book_id == @book.id)
        end

        def matching_rows(family, key)
          edition_ids = ::Books::Edition.where(book_id: @book.id).select(:id)
          candidates = ::Identifier.where(identifier_type: Key.types_for(family))
            .where(identifiable: @book)
            .or(::Identifier.where(identifier_type: Key.types_for(family), identifiable_type: "Books::Edition", identifiable_id: edition_ids))
            .order(:id).to_a
          rows = candidates.select { |row| Key.call(row.identifier_type, row.value) == key }
          rows << @identifier unless rows.any? { |row| row.id == @identifier.id }
          rows
        end

        def snapshot(row)
          {"holder_type" => row.identifiable_type, "holder_id" => row.identifiable_id,
           "identifier_type" => row.identifier_type, "value" => row.value, "source" => row.source}
        end

        def record(family, value, removed)
          rejection = ::Books::IdentifierRejection.find_or_initialize_by(book: @book, family: family, value: value)
          if rejection.persisted?
            rejection.note = [rejection.note, @note].join("\n\n")
            rejection.removed_rows += removed
          else
            rejection.assign_attributes(note: @note, rejected_by: @user, removed_rows: removed)
          end
          rejection.save!
          rejection
        end

        def not_found
          Result.new(success?: false, data: {code: :not_found}, errors: ["Not held by this book or its editions"])
        end
      end
    end
  end
end
