require "test_helper"

module Services
  module Lists
    class ContentTextTest < ActiveSupport::TestCase
      test "plain pasted text comes back line for line" do
        text = "1. Beloved - Toni Morrison\n2. Ulysses - James Joyce"
        assert_equal text, ContentText.call(text)
      end

      test "html list markup comes back one entry per line" do
        assert_equal "Beloved\nUlysses", ContentText.call("<ul><li>Beloved</li><li>Ulysses</li></ul>")
      end

      test "br, p, div, tr and headings break lines and blank lines are dropped" do
        html = "<h2>Top</h2><p>A<br>B</p><div>C</div><table><tr><td>D</td></tr><tr><td>E</td></tr></table><p></p><p></p><p></p><p>F</p>"
        assert_equal "Top\nA\nB\nC\nD\nE\nF", ContentText.call(html)
      end

      test "text before a list stays on its own line" do
        assert_equal "Intro\nA", ContentText.call("Intro<ul><li>A</li></ul>")
      end

      test "a nested list puts each item on its own line" do
        assert_equal "A\nB", ContentText.call("<ul><li>A<ul><li>B</li></ul></li></ul>")
      end

      test "table cells in a row are separated" do
        assert_equal "A\nB\nC", ContentText.call("<table><tr><td>A</td><td>B</td></tr><tr><td>C</td></tr></table>")
      end

      test "angle brackets in plain text are left alone" do
        assert_equal "1. The Book <Subtitle> - Author", ContentText.call("1. The Book <Subtitle> - Author")
      end

      test "deeply nested markup falls back to stripped text instead of raising" do
        html = ("<div>" * 500) + "Deep" + ("</div>" * 500)
        assert_equal "Deep", ContentText.call(html)
      end

      test "script and style content is dropped" do
        assert_equal "A\nB", ContentText.call("<style>p{color:red}</style><p>A</p><script>alert(1)</script><p>B</p>")
      end

      test "non-breaking spaces become spaces" do
        assert_equal "A B", ContentText.call("<p>A&nbsp;B</p>")
        assert_equal "A B", ContentText.call("A\u00A0B <b>x</b>").sub(" x", "")
      end

      test "capped returns the text and whether it was cut" do
        assert_equal ["abc", false], ContentText.capped("abc")
        text, cut = ContentText.capped("x" * (ContentText::CAP + 1))
        assert_equal [ContentText::CAP, true], [text.length, cut]
        assert_equal [nil, false], ContentText.capped(nil)
      end

      test "blank input is nil" do
        assert_nil ContentText.call("  ")
        assert_nil ContentText.call(nil)
      end
    end
  end
end
