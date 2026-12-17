# frozen_string_literal: true

require "test_helper"

class Books::AuthorDuplicates::CheckAuthorJobTest < ActiveSupport::TestCase
  def author_with_books
    ::Books::Author.create!(name: "Jane Quill").tap do |author|
      2.times { |n| ::Books::BookAuthor.create!(book: ::Books::Book.create!(title: "Quill #{n}"), author: author, position: 1) }
    end
  end

  def failed_result = Services::Books::AuthorDuplicates::CheckAuthor::Result.new(success?: false, errors: ["AI said no"])

  test "does nothing for an author that is gone" do
    Services::Books::AuthorDuplicates::CheckAuthor.expects(:call).never

    Books::AuthorDuplicates::CheckAuthorJob.new.perform(0, Time.current.to_f)
  end

  test "skips when the author was checked after the job was queued" do
    author = author_with_books
    queued_at = 1.minute.ago.to_f
    ::Books::AuthorDuplicateCheck.create!(author: author, checked_at: Time.current)
    Services::Books::AuthorDuplicates::CheckAuthor.expects(:call).never

    Books::AuthorDuplicates::CheckAuthorJob.new.perform(author.id, queued_at)
  end

  test "checks an author checked before the job was queued" do
    author = author_with_books
    ::Books::AuthorDuplicateCheck.create!(author: author, checked_at: 1.hour.ago)
    Services::Books::AuthorDuplicates::CheckAuthor.expects(:call).with(author: author)
      .returns(Services::Books::AuthorDuplicates::CheckAuthor::Result.new(success?: true, errors: []))

    Books::AuthorDuplicates::CheckAuthorJob.new.perform(author.id, Time.current.to_f)
  end

  test "raises when the check fails, so Sidekiq retries" do
    author = author_with_books
    Services::Books::AuthorDuplicates::CheckAuthor.stubs(:call).returns(failed_result)

    error = assert_raises(Books::AuthorDuplicates::CheckAuthorJob::CheckFailed) do
      Books::AuthorDuplicates::CheckAuthorJob.new.perform(author.id, Time.current.to_f)
    end
    assert_equal "AI said no", error.message
  end

  test "does not check while the failure brake is on, and leaves the row alone" do
    author = author_with_books
    check = ::Books::AuthorDuplicateCheck.create!(author: author, checked_at: 1.day.ago)
    before = check.reload.attributes
    Services::Books::AuthorDuplicates::FailureBrake.stubs(:on?).returns(true)
    Services::Books::AuthorDuplicates::CheckAuthor.expects(:call).never

    Books::AuthorDuplicates::CheckAuthorJob.new.perform(author.id, Time.current.to_f)

    assert_equal before, check.reload.attributes
  end

  test "runs on the author_duplicates queue with two retries" do
    options = Books::AuthorDuplicates::CheckAuthorJob.get_sidekiq_options
    assert_equal ["author_duplicates", 2], [options["queue"].to_s, options["retry"]]
  end
end
