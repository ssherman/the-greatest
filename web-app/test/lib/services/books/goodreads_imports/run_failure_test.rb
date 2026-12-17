# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module GoodreadsImports
      class RunFailureTest < ActiveSupport::TestCase
        include ActionMailer::TestHelper

        setup do
          ::Books::Goodreads::RunImportJob.stubs(:perform_in)
          @import = ::Books::GoodreadsImport.create!(user: users(:editor_user), status: :resolving)
        end

        test "an import that has moved on since it was seen is left alone" do
          ::Books::Goodreads::RunImportJob.expects(:perform_in).never

          assert_nil RunFailure.call(import_id: @import.id, status: :writing, run_number: 0, message: "boom")
          assert_nil RunFailure.call(import_id: @import.id, status: :resolving, run_number: 0, message: "boom", seen_updated_at: 1.day.ago)
          assert_equal ["resolving", 0], @import.reload.slice(:status, :run_failures).values
        end

        test "a failure that trying again cannot help fails the import at once" do
          assert_enqueued_emails 1 do
            assert_equal :failed, RunFailure.call(import_id: @import.id, status: :resolving, run_number: 0, message: "unreadable", retryable: false)
          end
          assert_equal ["failed", "unreadable"], @import.reload.slice(:status, :error).values
        end

        test "a member who asked is told only when the import has stopped for good" do
          @import.update!(email_when_done: true)
          assert_no_enqueued_emails { RunFailure.call(import_id: @import.id, status: :resolving, run_number: 0, message: "boom") }

          @import.reload.update!(status: :resolving, run_failures: 3)
          assert_enqueued_email_with(GoodreadsImportMailer, :stopped, args: [@import]) do
            RunFailure.call(import_id: @import.id, status: :resolving, run_number: 0, message: "boom")
          end
        end
      end
    end
  end
end
