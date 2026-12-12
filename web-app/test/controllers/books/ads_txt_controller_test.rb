require "test_helper"

module Books
  class AdsTxtControllerTest < ActionDispatch::IntegrationTest
    test "serves the AdSense line on the books host" do
      host! "dev-new.thegreatestbooks.org"

      get "/ads.txt"

      assert_response :success
      assert_equal "text/plain", response.media_type
      assert_equal "google.com, pub-2193700692946691, DIRECT, f08c47fec0942fa0\n", response.body
    end

    test "is not served on the music host" do
      host! "dev.thegreatestmusic.org"

      get "/ads.txt"

      assert_response :not_found
    end
  end
end
