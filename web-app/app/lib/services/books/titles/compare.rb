# frozen_string_literal: true

module Services
  module Books
    module Titles
      # Title comparison that ignores case, punctuation and spacing but keeps the
      # letters of every script and their diacritics ("vlnach" is not "vlnách").
      module Compare
        module_function

        def normalize(text)
          # Apostrophes vanish ("Don't" == "Dont"); other punctuation becomes a
          # space, except & # % @. Symbols (+ $ © ...) are kept: they change the
          # title ("C++ Primer" is not "C Primer").
          text.to_s.unicode_normalize(:nfc).downcase
            .delete("'’ʼ")
            .gsub(/(?![&#%@])\p{P}/, " ")
            .squish
        end

        def same?(a, b)
          normalize(a) == normalize(b)
        end

        # True when the title ends with the subtitle as whole words, after other
        # words of its own. A subtitle equal to the whole title is not "in" it.
        def subtitle_in_title?(title, subtitle)
          sub = normalize(subtitle)
          full = normalize(title)
          return false if sub.empty? || sub == full

          full.end_with?(" #{sub}")
        end
      end
    end
  end
end
