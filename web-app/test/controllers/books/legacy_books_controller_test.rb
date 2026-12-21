require "test_helper"

module Books
  class LegacyBooksControllerTest < ActionDispatch::IntegrationTest
    setup do
      host! "dev-new.thegreatestbooks.org"
      @book = books_books(:war_and_peace)
    end

    test "redirects the legacy canonical url permanently" do
      get "/books/#{@book.id}"

      assert_response :moved_permanently
      assert_redirected_to "/book/#{@book.slug}"
    end

    test "redirects the older items url permanently" do
      get "/items/#{@book.id}"

      assert_response :moved_permanently
      assert_redirected_to "/book/#{@book.slug}"
    end

    test "drops the legacy ranking configuration segment" do
      get "/rc/52/books/#{@book.id}"

      assert_response :moved_permanently
      assert_redirected_to "/book/#{@book.slug}"
    end

    test "404s for an unknown id" do
      get "/books/99999999"
      assert_response :not_found
    end

    test "a merged-away id redirects to the book it was merged into" do
      RecordRedirect.create!(item_type: "Books::Book", from_id: 999_000_001, to_id: @book.id)

      get "/books/999000001"

      assert_response :moved_permanently
      assert_redirected_to "/book/#{@book.slug}"
    end

    test "follows a chain of merges" do
      RecordRedirect.create!(item_type: "Books::Book", from_id: 999_000_001, to_id: 999_000_002)
      RecordRedirect.create!(item_type: "Books::Book", from_id: 999_000_002, to_id: @book.id)

      get "/books/999000001"

      assert_response :moved_permanently
      assert_redirected_to "/book/#{@book.slug}"
    end

    test "a deleted id 404s" do
      RecordRedirect.create!(item_type: "Books::Book", from_id: 999_000_001, to_id: nil)

      get "/books/999000001"

      assert_response :not_found
    end

    test "a redirect cycle 404s" do
      RecordRedirect.create!(item_type: "Books::Book", from_id: 999_000_001, to_id: 999_000_002)
      RecordRedirect.create!(item_type: "Books::Book", from_id: 999_000_002, to_id: 999_000_001)

      get "/books/999000001"

      assert_response :not_found
    end

    test "an author redirect row does not redirect a book" do
      RecordRedirect.create!(item_type: "Books::Author", from_id: 999_000_001, to_id: books_authors(:tolstoy).id)

      get "/books/999000001"

      assert_response :not_found
    end

    test "ranking_details redirects to the book" do
      get "/books/#{@book.id}/ranking_details"

      assert_response :moved_permanently
      assert_redirected_to "/book/#{@book.slug}"
    end

    test "ranking_details under a legacy ranking configuration redirects to the book" do
      get "/rc/52/books/#{@book.id}/ranking_details"

      assert_response :moved_permanently
      assert_redirected_to "/book/#{@book.slug}"
    end

    # The regression guard for the friendly_id slug-before-id collision.
    test "a numeric slug and the same number as an id resolve to different books" do
      target = books_books(:crime_and_punishment)
      collider = Books::Book.create!(title: "Collider Volume One", slug: target.id.to_s)

      get "/book/#{target.id}"
      assert_response :success
      assert_equal collider.id, @controller.view_assigns["book"].id

      get "/books/#{target.id}"
      assert_response :moved_permanently
      assert_redirected_to "/book/#{target.slug}"
    end
  end
end
