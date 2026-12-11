require "test_helper"

module Books
  class LayoutTest < ActionDispatch::IntegrationTest
    setup do
      host! "dev-new.thegreatestbooks.org"
    end

    test "the body runs the books--ads controller" do
      get "/"

      assert_response :success
      assert_select "body[data-controller~=?]", "books--ads"
    end

    # The nav links partial is rendered twice -- once in the desktop bar, once
    # in the drawer panel. A plain assert_select passes when one copy is
    # missing, which is exactly the edit this guards against.
    test "nav links render in both the desktop bar and the drawer panel" do
      get "/"

      assert_response :success
      assert_select ".navbar-center a[href=?]", "/authors", count: 1
      assert_select "#books-nav-drawer-panel a[href=?]", "/authors", count: 1
    end

    test "the drawer panel is a sibling of the drawer content, not inside it" do
      get "/"

      assert_select "div.drawer > div.drawer-content"
      assert_select "div.drawer > div.drawer-side #books-nav-drawer-panel"
      assert_select "div.drawer-content #books-nav-drawer-panel", count: 0
    end

    test "the hamburger is a label pointing at the drawer toggle" do
      get "/"

      assert_select "#books-nav-drawer-button[for=?]", "books-nav-drawer"
      assert_select "input#books-nav-drawer[type=?]", "checkbox"
    end

    # The overlay label is the only way to close the drawer without JavaScript.
    test "the drawer has an overlay label that closes it" do
      get "/"

      assert_select ".drawer-side label.drawer-overlay[for=?]", "books-nav-drawer"
    end

    GTAG_SRC = "https://www.googletagmanager.com/gtag/js?id=G-NNXC2XRY9X"

    # In <head>, not <body>: Turbo re-runs inline body scripts on every visit,
    # which would re-send gtag('config', ...) and double-count page views.
    test "production loads the GA4 tag once, in the head" do
      Rails.env.stubs(:production?).returns(true)

      get "/"

      assert_response :success
      assert_select "head script[src=?]", GTAG_SRC, count: 1
      assert_select "body script[src=?]", GTAG_SRC, count: 0
      assert_includes response.body, "gtag('config', 'G-NNXC2XRY9X')"
    end

    test "GA4 sets the consent default before config" do
      Rails.env.stubs(:production?).returns(true)

      get "/"

      body = response.body
      assert_operator body.index("gtag('consent', 'default'"), :<, body.index("gtag('config', 'G-NNXC2XRY9X')")
      %w[GB CH DE NO].each { |code| assert_includes body, "'#{code}'" }
      assert_includes body, "wait_for_update"
      assert_select "head script[data-turbo-track=reload]:not([src])", text: /gtag\(.consent./, count: 1
    end

    test "the GA4 tag is not rendered outside production" do
      get "/"

      assert_response :success
      assert_select "script[src*=?]", "googletagmanager.com", count: 0
    end

    test "no ad config or page marker by default outside production" do
      get "/"

      assert_select "meta[name=tg-ads-config]", count: 0
      assert_select "body[data-tg-ads-page]", count: 0
    end

    test "the tg_ads_dev cookie turns ads on outside production" do
      cookies["tg_ads_dev"] = "1"

      get "/"

      assert_select "meta[name=tg-ads-config][data-client=?]", "ca-pub-2193700692946691"
      assert_select "meta[name=tg-ads-config][data-real-load-after-ms=?]", "180000"
      # A <meta name> without content is invalid HTML.
      assert_select "meta[name=tg-ads-config][content]", count: 1
      assert_select "body[data-tg-ads-page=?]", "1"
    end

    test "production follows BOOKS_ADS_ENABLED and ignores the dev cookie" do
      Rails.env.stubs(:production?).returns(true)
      cookies["tg_ads_dev"] = "1"
      ads = Rails.application.config.x.books_ads
      original = ads.enabled
      begin
        ads.enabled = false
        get "/"
        assert_select "meta[name=tg-ads-config]", count: 0

        ads.enabled = true
        get "/"
        assert_select "meta[name=tg-ads-config]", count: 1
      ensure
        ads.enabled = original
      end
    end
  end
end
