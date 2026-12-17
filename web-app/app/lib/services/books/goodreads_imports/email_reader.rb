# frozen_string_literal: true

module Services
  module Books
    module GoodreadsImports
      # Sends the member the one email they asked for at the upload (or on the
      # progress page), once their import is complete or has failed for good.
      #
      # One per import, whatever happens to it afterwards: emailed_at is set
      # first, by an update only one caller can win, so an admin's rerun sends
      # nothing more. An error is logged and goes no further: the import is
      # finished, and neither it nor the admin's email depends on this one.
      class EmailReader
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        def self.call(import:)
          new(import: import).call
        end

        def initialize(import:)
          @import = import
        end

        def call
          return done(false) unless wanted? && claim

          mail = @import.failed? ? GoodreadsImportMailer.stopped(@import) : GoodreadsImportMailer.finished(@import)
          mail.deliver_later
          done(true)
        rescue => e
          Rails.logger.error("#{self.class.name}: emailing the member of Goodreads import #{@import.id} failed: #{e.class}: #{e.message}")
          Result.new(success?: false, data: {sent: false}, errors: [e.message])
        end

        private

        def wanted?
          (@import.complete? || @import.failed?) && !@import.review_rejected? && @import.user.email.present?
        end

        # Not update!: the stamp is bookkeeping, not a change to the import.
        def claim
          ::Books::GoodreadsImport.where(id: @import.id, email_when_done: true, emailed_at: nil)
            .update_all(emailed_at: Time.current) == 1
        end

        def done(sent)
          Result.new(success?: true, data: {sent: sent}, errors: [])
        end
      end
    end
  end
end
