# frozen_string_literal: true

require "test_helper"

class FooterComponentTest < ViewComponent::TestCase
  DOMAINS = [:books, :music, :games].freeze

  def render_footer(domain)
    render_inline(FooterComponent.new(domain: domain))
  end

  DOMAINS.each do |domain|
    test "#{domain} footer links to the policy pages" do
      render_footer(domain)

      assert_selector "a[href='/privacy_policy']", text: "Privacy Policy"
      assert_selector "a[href='/deletion_policy']", text: "Deletion Policy"
    end

    test "#{domain} footer links to news and support" do
      render_footer(domain)

      assert_selector "a[href='/news']", text: "News"
      assert_selector "a[href='/membership']", text: "Support"
    end

    test "#{domain} footer links to the API docs" do
      render_footer(domain)

      assert_selector "footer a[href='/developers']", count: 1
    end

    # The year is computed, not typed: the music and games footers this replaces
    # both said 2025, hardcoded, and had been wrong since January.
    test "#{domain} footer credits the company and the current year" do
      render_footer(domain)

      assert_selector "footer", text: /Copyright . #{Time.current.year}\b/
      assert_selector "footer", text: /The Greatest LLC/
    end

    # A link with no destination, or one pointing at "#", is the failure mode of
    # a footer assembled from a table of route helpers: a typo'd or nil path
    # renders as a link that looks fine and goes nowhere.
    test "#{domain} footer has no link without a real destination" do
      render_footer(domain)

      hrefs = page.native.css("a").map { |a| a["href"] }

      assert_predicate hrefs.length, :positive?, "rendered no links at all"
      assert_empty hrefs.select { |href| href.nil? || href.empty? || href == "#" }
    end

    test "#{domain} footer opens the contact form rather than a mail client" do
      render_footer(domain)

      assert_selector "button", text: "Contact"
      assert_no_selector "footer a[href^='mailto:']"
    end

    test "#{domain} footer carries the contact dialog and its turbo target" do
      render_footer(domain)

      assert_selector "dialog#contact_modal"
      assert_selector "#contact_modal_body"
    end

    # The footer is on every edge-cached page. If any per-visitor value were
    # rendered here, Cloudflare would serve one person's data to the next.
    #
    # Stubs the ViewComponent test controller rather than Current.user --
    # Current declares only `domain` (see app/models/current.rb), so
    # Current.user doesn't exist. vc_test_controller is what
    # FooterComponent's helpers.current_user actually resolves through in
    # this test harness.
    test "#{domain} footer renders identical HTML signed in and signed out" do
      signed_out = render_footer(domain).to_html

      vc_test_controller.stubs(:current_user).returns(users(:regular_user))
      signed_in = render_footer(domain).to_html

      assert_equal signed_out, signed_in
    end
  end

  test "books footer links to the books browse pages" do
    render_footer(:books)

    assert_selector "a[href='/authors']", text: "Authors"
    assert_selector "a[href='/categories']", text: "Categories"
    assert_selector "a[href='/countries']", text: "Origins"
    assert_selector "a[href='/lists']", text: "Lists"
  end

  test "music footer links to the music browse pages" do
    render_footer(:music)

    assert_selector "a[href='/albums']", text: "Albums"
    assert_selector "a[href='/songs']", text: "Songs"
    assert_selector "a[href='/artists']", text: "Artists"
    assert_selector "a[href='/lists']", text: "Lists"
  end

  test "games footer links to the games browse pages" do
    render_footer(:games)

    assert_selector "a[href='/']", text: "Games"
    assert_selector "a[href='/lists']", text: "Lists"
  end

  DOMAINS.each do |domain|
    test "#{domain} footer links to its rankings explainer" do
      render_footer(domain)

      assert_selector "a[href='/rankings']", text: "Ranking Details"
    end
  end

  # The social accounts are books accounts, so a music or games visitor must not
  # be pointed at them.
  test "books footer links to the books social accounts" do
    render_footer(:books)

    assert_selector "a[href='https://twitter.com/thegreatestbks']"
    assert_selector "a[href='https://discord.gg/8JE9fpMtZp']"
    assert_selector "a[href='https://www.facebook.com/profile.php?id=61555129978566']"
    assert_selector "a[href='https://www.instagram.com/thegreatestbooksever/']"
  end

  [:music, :games].each do |domain|
    test "#{domain} footer carries no social links" do
      render_footer(domain)

      assert_selector "a[href='/news']" # positive control: the footer did render
      assert_no_selector "a[href^='https://twitter.com']"
      assert_no_selector "a[href^='https://discord.gg']"
      assert_no_selector "a[href^='https://www.facebook.com']"
      assert_no_selector "a[href^='https://www.instagram.com']"
    end
  end

  # Every social link is an icon with no visible text, so without an accessible
  # name a screen reader announces four links called "link".
  test "each social link has an accessible name" do
    render_footer(:books)

    page.native.css("a[href^='https://']").each do |link|
      assert_predicate link["aria-label"].to_s, :present?,
        "social link to #{link["href"]} has no aria-label"
    end
  end

  # Exactly one contentinfo landmark. daisyUI's footer examples nest two
  # <footer> elements as siblings, which announces the page as having two
  # footers.
  test "renders a single footer landmark" do
    render_footer(:books)

    assert_selector "footer", count: 1
  end

  test "books footer carries the affiliate disclosure" do
    render_footer(:books)

    assert_text "As an Amazon Associate we earn from qualifying purchases."
    assert_text "Bookshop.org purchases support independent bookstores."
  end

  test "music footer does not carry the affiliate disclosure" do
    render_footer(:music)

    assert_no_text "As an Amazon Associate"
  end

  # A domain with no entry must fail loudly at render time rather than produce a
  # footer with no links, which looks deliberate.
  test "refuses to render for a domain it has no link set for" do
    assert_raises(KeyError) { render_footer(:nonexistent) }
  end
end
