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

      test "br, p, div, tr and headings break lines and runs of blank lines collapse to one" do
        html = "<h2>Top</h2><p>A<br>B</p><div>C</div><table><tr><td>D</td></tr><tr><td>E</td></tr></table><p></p><p></p><p></p><p>F</p>"
        assert_equal "Top\nA\nB\nC\nD\nE\n\nF", ContentText.call(html)
      end

      test "blank input is nil" do
        assert_nil ContentText.call("  ")
        assert_nil ContentText.call(nil)
      end
    end
  end
end
