require "test_helper"

class Books::PurgeShowPagesJobTest < ActiveSupport::TestCase
  setup do
    @book = books_books(:war_and_peace)
    @author = books_authors(:tolstoy)
  end

  def with_token(value)
    original = ENV["CLOUDFLARE_CACHE_PURGE_TOKEN"]
    ENV["CLOUDFLARE_CACHE_PURGE_TOKEN"] = value
    yield
  ensure
    ENV["CLOUDFLARE_CACHE_PURGE_TOKEN"] = original
  end

  test "purges the canonical book and author pages in one request" do
    host = Rails.application.config.domains[:books]
    service = mock("purge_service")
    service.expects(:purge_urls).with(:books, ["https://#{host}/book/#{@book.slug}", "https://#{host}/author/#{@author.slug}"])
      .returns({success: true})
    Cloudflare::PurgeService.expects(:new).returns(service)

    with_token("test-token") { Books::PurgeShowPagesJob.new.perform([@book.id], [@author.id]) }
  end

  # config.domains values may hold a comma-separated list (see DomainConstraint).
  # Each host caches its own copy of a page, so each one is purged.
  test "purges the pages on every host the books domain lists" do
    original = Rails.application.config.domains[:books]
    Rails.application.config.domains[:books] = "books.test,books-alt.test"
    service = mock("purge_service")
    service.expects(:purge_urls).with(:books, [
      "https://books.test/book/#{@book.slug}", "https://books-alt.test/book/#{@book.slug}",
      "https://books.test/author/#{@author.slug}", "https://books-alt.test/author/#{@author.slug}"
    ]).returns({success: true})
    Cloudflare::PurgeService.expects(:new).returns(service)

    with_token("test-token") { Books::PurgeShowPagesJob.new.perform([@book.id], [@author.id]) }
  ensure
    Rails.application.config.domains[:books] = original
  end

  test "does nothing without a Cloudflare token, or with nothing left to purge" do
    Cloudflare::PurgeService.expects(:new).never

    with_token(nil) { Books::PurgeShowPagesJob.new.perform([@book.id], [@author.id]) }
    with_token("test-token") { Books::PurgeShowPagesJob.new.perform([-1], []) }
  end
end
