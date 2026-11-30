# frozen_string_literal: true

module Services
  module Books
    module IdentifierRejections
      # Undoes a rejection: deletes it, then puts every row it removed back on
      # the book or edition that held it, with its original type, value and
      # source. The rejection goes first because Identifier refuses a rejected
      # value. All in one transaction.
      #
      # A row is skipped, and reported, when its holder is gone ("holder no
      # longer exists"), when its edition now belongs to another book ("edition
      # now belongs to book N"), or when the holder already has it ("already
      # present"). data: {restored: [Identifier], skipped: [{row:, reason:}]}.
      # An ISBN, EAN or ASIN restore re-picks the buy links after commit, as
      # Reject does.
      class Restore
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        def self.call(rejection:)
          new(rejection).call
        end

        def initialize(rejection)
          @rejection = rejection
        end

        def call
          restored = []
          skipped = []
          ::ActiveRecord::Base.transaction do
            @rejection.destroy!
            @rejection.removed_rows.each do |row|
              reason = skip_reason(row)
              if reason
                skipped << {row: row, reason: reason}
              else
                restored << put_back(row)
              end
            end
          end
          if Reject::BUY_LINK_FAMILIES.include?(@rejection.family)
            ::Books::IdentifierRejectionBuyLinksJob.perform_async(@rejection.book_id)
          end
          Result.new(success?: true, data: {restored: restored, skipped: skipped}, errors: [])
        end

        private

        def holder_for(row)
          case row["holder_type"]
          when "Books::Book" then ::Books::Book.find_by(id: row["holder_id"])
          when "Books::Edition" then ::Books::Edition.find_by(id: row["holder_id"])
          end
        end

        def skip_reason(row)
          holder = holder_for(row)
          return "holder no longer exists" unless holder
          return "edition now belongs to book #{holder.book_id}" if holder.is_a?(::Books::Edition) && holder.book_id != @rejection.book_id
          return "already present" if ::Identifier.exists?(identifiable: holder, identifier_type: row["identifier_type"], value: row["value"])

          nil
        end

        def put_back(row)
          ::Identifier.create!(identifiable: holder_for(row), identifier_type: row["identifier_type"],
            value: row["value"], source: row["source"])
        end
      end
    end
  end
end
