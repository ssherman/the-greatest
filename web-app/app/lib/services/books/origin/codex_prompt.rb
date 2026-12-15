# frozen_string_literal: true

module Services
  module Books
    module Origin
      # Builds the prompt the owner pastes into Codex (which has the admin MCP server) to
      # re-judge every book left without exactly one origin after the country cleanup.
      # Codex reads each book with get_admin_book and writes one origin with set_book_origin.
      class CodexPrompt
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        PLACEHOLDER_SLUGS = %w[unknown multiple mulitple mixed].freeze

        HOME_NATIONS = <<~TEXT.chomp.freeze
          Home nations: British means England and Great Britain as a whole, in any era. Use Scottish and Welsh for writers from those nations. Use Irish for anywhere on the island of Ireland, before and after 1921. Never answer English or Northern Irish.
        TEXT

        ID_LINE_WIDTH = 100

        # Parses comma/whitespace separated ids. Raises ArgumentError naming every bad token.
        def self.parse_ids(text)
          tokens = text.to_s.split(/[,\s]+/).map(&:strip).reject(&:blank?)
          parsed = tokens.map { |t| [t, Integer(t, 10, exception: false)] }
          bad = parsed.select { |_, n| n.nil? }.map(&:first)
          raise ArgumentError, "Not numeric ids: #{bad.join(", ")}" if bad.any?
          parsed.map(&:last)
        end

        def self.call(extra_ids: []) = new(extra_ids: extra_ids).call

        def initialize(extra_ids: [])
          @extra_ids = Array(extra_ids).map(&:to_i)
        end

        def call
          ids = book_ids
          Result.new(success?: true, data: {prompt: build(ids), book_ids: ids}, errors: [])
        end

        private

        # Books with more than one origin row, plus the caller's extra ids (books the cleanup
        # left with no origin). Books with none otherwise belong to the origin enrichment queue.
        def book_ids
          multi = ::Books::BookCountry.group(:book_id).having("COUNT(*) > 1").pluck(:book_id)
          extra = ::Books::Book.where(id: @extra_ids).pluck(:id)
          (multi + extra).uniq.sort
        end

        def allowed_names
          ::Books::Country.where.not(slug: PLACEHOLDER_SLUGS).order(:name).pluck(:name) + %w[Multiple Unknown]
        end

        def wrapped_ids(ids)
          lines = [+""]
          ids.each do |id|
            token = "#{id},"
            lines << +"" if lines.last.size + token.size + 1 > ID_LINE_WIDTH && lines.last.present?
            lines.last << " " if lines.last.present?
            lines.last << token
          end
          lines.join("\n").chomp(",")
        end

        def build(ids)
          <<~PROMPT
            You are fixing book origins in The Greatest Books catalogue. Every book must end with exactly one origin: a country, Unknown or Multiple. The books listed below currently have several origins, or were left without one by the country cleanup.

            Work the books one at a time:
            1. Read the book and its current origins with get_admin_book. The response includes an origins array of country names.
            2. Research it on the web when the record does not settle it.
            3. Decide under the rules and the home-nation convention below.
            4. Call set_book_origin exactly once, with {"country": "<name>"} where the name is copied from the allowed list below.
            5. Never invent or respell a name. When no listed name fits, send Unknown.
            6. A 422 means the name is not on the list: pick again from the list. Do not retry it as sent.
            7. If your second pick also gets a 422, send Unknown and note that in the log line.
            8. Keep a log line per book: id, title, old origins, new origin, and one reason.

            Origin rules:
            #{Services::Ai::Tasks::Books::BookOriginTask::RULES}

            #{HOME_NATIONS}

            Allowed origins (one per line, copy exactly):
            #{allowed_names.join("\n")}

            Books to fix (#{ids.size}), by id:
            #{wrapped_ids(ids)}
          PROMPT
        end
      end
    end
  end
end
