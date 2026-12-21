require "test_helper"

module Books
  class IconsTest < ActionDispatch::IntegrationTest
    setup do
      host! Rails.application.config.domains[:books]
    end

    test "the web manifest is served as application/manifest+json" do
      get "/icons/books/site.webmanifest"

      assert_response :success
      assert_equal "application/manifest+json", response.media_type
    end

    test "the root favicon redirects to the books favicon" do
      get "/favicon.ico"

      assert_response :moved_permanently
      assert response.location.end_with?("/icons/books/favicon.ico"), response.location
    end

    test "the root apple-touch icon redirects to the books one" do
      get "/apple-touch-icon.png"

      assert_response :moved_permanently
      assert response.location.end_with?("/icons/books/apple-touch-icon.png"), response.location
    end

    test "the precomposed apple-touch icon redirects to the books one" do
      get "/apple-touch-icon-precomposed.png"

      assert_response :moved_permanently
      assert response.location.end_with?("/icons/books/apple-touch-icon.png"), response.location
    end

    # Without an explicit header, Rack::ETag stamps the redirect no-cache and
    # Cloudflare sends every request (about 2.5 a second at launch) to origin.
    %w[/favicon.ico /apple-touch-icon.png /apple-touch-icon-precomposed.png].each do |path|
      test "the #{path} redirect can be edge cached" do
        get path

        assert_response :moved_permanently
        assert_equal "public, max-age=86400", response.headers["Cache-Control"]
        assert_nil response.headers["Set-Cookie"], "a cookie would stop the edge caching it"
      end
    end

    test "the books favicon redirect does not answer on the music host" do
      host! Rails.application.config.domains[:music].to_s.split(",").first

      get "/favicon.ico"

      assert_response :not_found
    end

    test "every icon the web manifest lists is served" do
      get "/icons/books/site.webmanifest"
      icons = JSON.parse(response.body).fetch("icons")

      assert_not_empty icons
      icons.each do |icon|
        get "/icons/books/#{icon.fetch("src")}"
        assert_response :success, "manifest icon #{icon["src"]} is missing"
        assert_equal icon.fetch("type"), response.media_type
      end
    end
  end
end
