# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module GoodreadsImports
      class EmailReaderTest < ActiveSupport::TestCase
        include ActionMailer::TestHelper

        setup do
          @import = ::Books::GoodreadsImport.create!(user: users(:regular_user), status: :complete, email_when_done: true)
        end

        test "a finished import sends its one email, however often it is asked" do
          assert_enqueued_email_with GoodreadsImportMailer, :finished, args: [@import] do
            assert EmailReader.call(import: @import).data[:sent]
          end
          assert_not_nil @import.reload.emailed_at

          assert_no_enqueued_emails { assert_not EmailReader.call(import: @import).data[:sent] }
        end

        test "an import that failed for good says it stopped" do
          @import.update!(status: :failed)

          assert_enqueued_email_with(GoodreadsImportMailer, :stopped, args: [@import]) { EmailReader.call(import: @import) }
        end

        test "nothing is sent when it was not asked for, is still running, was rejected, or there is no address" do
          [{email_when_done: false}, {status: :verifying}, {status: :queued}, {status: :failed, review_status: :rejected}].each do |state|
            @import.update!({email_when_done: true, status: :complete, review_status: :pending}.merge(state))
            assert_no_enqueued_emails { EmailReader.call(import: @import) }
          end
          @import.update!(status: :complete, review_status: :pending)
          @import.user.stubs(:email).returns(nil)
          assert_no_enqueued_emails { EmailReader.call(import: @import) }
          assert_nil @import.reload.emailed_at
        end

        test "an error is logged, not raised" do
          GoodreadsImportMailer.stubs(:finished).raises(Redis::CannotConnectError, "mail queue down")
          Rails.logger.expects(:error).with(includes("mail queue down"))

          assert_not EmailReader.call(import: @import).success?
        end
      end
    end
  end
end
