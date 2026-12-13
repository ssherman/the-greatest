# frozen_string_literal: true

module Services
  module Lists
    # Turns a list's pasted books text into plain text, one entry per line.
    # New-site submitters paste plain text; admin and wizard pastes can be HTML.
    class ContentText
      CAP = 100_000
      BLOCKS = "li, p, br, div, tr, td, th, ul, ol, table, h1, h2, h3, h4, h5, h6"
      # Only real markup counts as HTML, so "The Book <Subtitle>" stays as typed.
      TAG = %r{</?(?:p|br|div|ul|ol|li|table|tr|td|th|h[1-6]|span|a|b|i|em|strong|html|body)\b[^>]*>}i

      # The text plus whether it was cut at CAP, converted once.
      def self.capped(raw)
        text = call(raw)
        cap(text)
      end

      # Cuts an already-plain string at CAP: [text, truncated].
      def self.cap(text)
        return [nil, false] if text.nil?
        [text.slice(0, CAP), text.length > CAP]
      end

      def self.call(raw)
        text = raw.to_s.strip
        return nil if text.empty?
        text = html_to_text(text) if text.match?(TAG)
        text.tr(" ", " ").lines.map(&:strip).reject(&:empty?).join("\n").presence
      end

      def self.html_to_text(html)
        fragment = Nokogiri::HTML5.fragment(html)
        fragment.css("script, style").each(&:remove)
        fragment.css(BLOCKS).each do |node|
          node.add_previous_sibling("\n")
          node.add_next_sibling("\n")
        end
        fragment.text
      rescue ArgumentError, Nokogiri::SyntaxError
        html.gsub(/<[^>]*>/, "\n")
      end
      private_class_method :html_to_text
    end
  end
end
