# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module GoodreadsImports
      # The real job, run and sweep against one worker thread and a queue that
      # is popped in order, with ResolveImport stubbed to use up its slice.
      class OneLiveRunTest < ActiveSupport::TestCase
        include GoodreadsImportHelper

        setup do
          stub_fetch_gate
          ::Books::Goodreads::FetchPageJob.stubs(:request)
          RequestLookups.stubs(:call)
          @queue = []
          ::Books::Goodreads::RunImportJob.stubs(:perform_async).with { |*args| @queue << args }
          ::Books::Goodreads::RunImportJob.stubs(:perform_in).with { |_delay, *args| @queue << args }
          @slice = ResolveImport::Result.new(success?: true, data: {finished: false}, errors: [])
          ResolveImport.stubs(:call).returns(@slice)
        end

        def long_import(name)
          user = User.create!(email: "#{name}@example.com", role: :user, email_verified: false)
          user.goodreads_imports.create!(status: :queued, rows_count: 5).tap do |import|
            ::Books::Goodreads::RunImportJob.push(import.id)
          end
        end

        def number_of(import)
          ::Books::GoodreadsImport.where(id: import.id).pick(:run_number)
        end

        # One pop of the worker; true when it did a slice of work.
        def work
          id, number = @queue.shift
          before = ::Books::GoodreadsImport.where(id: id).pick(:run_number)
          ::Books::Goodreads::RunImportJob.new.perform(id, number)
          ::Books::GoodreadsImport.where(id: id).pick(:run_number) != before
        end

        test "jobs never multiply however busy the queue, and a short import queued late runs within a round" do
          first = long_import("long-one")
          second = long_import("long-two")
          imports = [first, second]
          short = nil
          done_after = nil
          slices = 0

          while slices < 20
            if work
              slices += 1
              RecoverImports.call if slices.even?
            end

            imports.each do |import|
              live = @queue.select { |id, number| id == import.id && number == number_of(import) }.uniq
              assert_operator live.size, :<=, 1, "more than one live job for import #{import.id} after #{slices} slices"
            end
            # Per import: its live job, the sweep's copy of it, and a dead one not yet popped.
            assert_operator @queue.size, :<=, 3 * (short ? 3 : 2), "the queue grew to #{@queue.size} jobs after #{slices} slices"

            if slices == 16 && short.nil?
              short = long_import("short-one")
              short.update!(rows_count: 1)
              ResolveImport.stubs(:call).with { |import:, **| import.id == short.id }
                .returns(ResolveImport::Result.new(success?: true, data: {finished: true}, errors: []))
              WriteLibrary.stubs(:call)
              Approve.stubs(:call).returns(Approve::Result.new(success?: true, data: {}, errors: []))
              done_after = slices
            end
            break if short&.reload&.complete?
          end

          assert short.reload.complete?, "the short import never completed"
          assert_operator slices - done_after, :<=, 3
        end
      end
    end
  end
end
