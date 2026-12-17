# frozen_string_literal: true

require "test_helper"

class Books::AuthorDuplicates::SchedulerJobTest < ActiveSupport::TestCase
  setup do
    @settings = Rails.configuration.x.author_duplicates
    @original = @settings.enabled
    @settings.enabled = true
    Sidekiq::Queue.stubs(:new).with("author_duplicates").returns(stub(size: 0))
  end

  teardown { @settings.enabled = @original }

  test "does nothing when the switch is off" do
    @settings.enabled = false
    Services::Books::AuthorDuplicates::DueAuthors.expects(:ids).never
    Sidekiq::Testing.fake! { Books::AuthorDuplicates::SchedulerJob.new.perform }
  end

  test "queues nothing while the failure brake is on" do
    Services::Books::AuthorDuplicates::FailureBrake.stubs(:on?).returns(true)
    Services::Books::AuthorDuplicates::DueAuthors.expects(:ids).never
    Sidekiq::Testing.fake! do
      Books::AuthorDuplicates::CheckAuthorJob.jobs.clear
      Books::AuthorDuplicates::SchedulerJob.new.perform
      assert_empty Books::AuthorDuplicates::CheckAuthorJob.jobs
    end
  end

  test "does nothing at or above low water" do
    Sidekiq::Queue.stubs(:new).with("author_duplicates").returns(stub(size: @settings.low_water))
    Services::Books::AuthorDuplicates::DueAuthors.expects(:ids).never
    Sidekiq::Testing.fake! do
      Books::AuthorDuplicates::CheckAuthorJob.jobs.clear
      Books::AuthorDuplicates::SchedulerJob.new.perform
      assert_empty Books::AuthorDuplicates::CheckAuthorJob.jobs
    end
  end

  test "enqueues one job per due author, in order, all with one queued_at" do
    Services::Books::AuthorDuplicates::DueAuthors.expects(:ids).with(limit: @settings.batch_size).returns([5, 4])
    Sidekiq::Testing.fake! do
      Books::AuthorDuplicates::CheckAuthorJob.jobs.clear
      Books::AuthorDuplicates::SchedulerJob.new.perform
      args = Books::AuthorDuplicates::CheckAuthorJob.jobs.map { |j| j["args"] }
      assert_equal [5, 4], args.map(&:first)
      assert_equal 1, args.map(&:last).uniq.size
      assert_in_delta Time.current.to_f, args.first.last, 60
    end
  end

  test "does not look at how many pairs are waiting" do
    600.times { |i| DuplicateCandidate.insert({item_type: "Books::Book", item_a_id: i + 1, item_b_id: i + 100_000, source: 7, status: 0, occurrences: 1, created_at: Time.current, updated_at: Time.current}) }
    Services::Books::AuthorDuplicates::DueAuthors.expects(:ids).returns([7])
    Sidekiq::Testing.fake! do
      Books::AuthorDuplicates::CheckAuthorJob.jobs.clear
      Books::AuthorDuplicates::SchedulerJob.new.perform
      assert_equal 1, Books::AuthorDuplicates::CheckAuthorJob.jobs.size
    end
  end
end
