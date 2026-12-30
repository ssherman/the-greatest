require "test_helper"

module Api
  class HostTest < ActiveSupport::TestCase
    test "base_url is https on the configured host for the current domain" do
      Current.domain = :books
      assert_equal "https://dev-new.thegreatestbooks.org", Host.base_url

      Current.domain = :music
      assert_equal "https://dev.thegreatestmusic.org", Host.base_url
    end

    test "an explicit domain wins over Current" do
      Current.domain = :books
      assert_equal "https://dev.thegreatest.games", Host.base_url(:games)
    end

    test "a comma-separated domain setting uses its first host" do
      Rails.application.config.stubs(:domains).returns(books: "a.example.org,b.example.org")

      assert_equal "https://a.example.org", Host.base_url(:books)
    end

    test "no current domain falls back to books, the same default the site uses" do
      Current.domain = nil
      assert_equal "https://dev-new.thegreatestbooks.org", Host.base_url
    end

    test "own? is true for a configured host and anything under its registrable domain" do
      %w[dev-new.thegreatestbooks.org thegreatestbooks.org www.thegreatestbooks.org new.thegreatestbooks.org
        THEGREATESTBOOKS.ORG thegreatestbooks.org. thegreatestmusic.org www.thegreatest.games
        thegreatestmovies.org].each { |host| assert Host.own?(host), host }
    end

    test "own? is false for other hosts, lookalikes included" do
      %w[example.org notthegreatestbooks.org thegreatestbooks.org.example.com thegreatestbooks.com games org
        openlibrary.org].each { |host| refute Host.own?(host), host }
      refute Host.own?(nil)
      refute Host.own?("")
    end

    test "own? reads every host of a comma-separated domain setting" do
      Rails.application.config.stubs(:domains).returns(books: "a.example.org,www.other.net", music: "localhost")

      %w[example.org x.example.org other.net localhost].each { |host| assert Host.own?(host), host }
      refute Host.own?("example.net")
    end
  end
end
