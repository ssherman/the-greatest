require "test_helper"

module Books
  class LegacyAuthorsControllerTest < ActionDispatch::IntegrationTest
    setup do
      host! "dev-new.thegreatestbooks.org"
      @author = books_authors(:tolstoy)
    end

    test "redirects the legacy author url to the slug url" do
      get "/authors/#{@author.id}"

      assert_redirected_to "/author/#{@author.slug}"
      assert_response :moved_permanently
    end

    test "redirects the legacy all_books url to the slug url" do
      get "/authors/#{@author.id}/all_books"

      assert_redirected_to "/author/#{@author.slug}/all-books"
      assert_response :moved_permanently
    end

    test "a merged-away id redirects to the survivor" do
      RecordRedirect.create!(item_type: "Books::Author", from_id: 999_000_001, to_id: @author.id)

      get "/authors/999000001"

      assert_response :moved_permanently
      assert_redirected_to "/author/#{@author.slug}"
    end

    test "a merged-away all_books url redirects to the survivor's all-books page" do
      RecordRedirect.create!(item_type: "Books::Author", from_id: 999_000_001, to_id: @author.id)

      get "/authors/999000001/all_books"

      assert_response :moved_permanently
      assert_redirected_to "/author/#{@author.slug}/all-books"
    end

    test "a deleted author id 404s" do
      RecordRedirect.create!(item_type: "Books::Author", from_id: 999_000_001, to_id: nil)

      get "/authors/999000001"

      assert_response :not_found
    end

    test "redirects legacy view urls to the index" do
      get "/authors/view/condensed"

      assert_redirected_to "/authors"
      assert_response :moved_permanently
    end

    test "404s for an unknown legacy id" do
      get "/authors/999999999"

      assert_response :not_found
    end

    # The regression guard for the friendly_id slug-before-id collision (mirrors
    # legacy_books_controller_test.rb's collider test): a numeric id lookup must
    # never fall back to matching some other author's slug.
    test "does not fall back to a slug lookup" do
      Books::Author.create!(name: "Collider Author", slug: @author.id.to_s)

      get "/authors/#{@author.id}"

      assert_redirected_to "/author/#{@author.slug}"
      assert_response :moved_permanently
    end
  end
end
