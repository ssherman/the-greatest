# frozen_string_literal: true

module Services
  module Lists
    # Turns a list's pasted books text into plain text, one entry per line.
    # New-site submitters paste plain text; admin and wizard pastes can be HTML.
    class ContentText
      CAP = 100_000
      BREAKING = "li, p, br, div, tr, h1, h2, h3, h4, h5, h6"

      def self.call(raw)
        text = raw.to_s.strip
        return nil if text.empty?
        return text unless text.include?("<")

        fragment = Nokogiri::HTML5.fragment(text)
        fragment.css(BREAKING).each { |node| node.add_next_sibling("\n") }
        lines = fragment.text.lines.map(&:strip).join("\n")
        lines.gsub(/\n{3,}/, "\n\n").strip.presence
      end
    end
  end
end
