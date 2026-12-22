# frozen_string_literal: true

module Services
  module Corrections
    # A read-only export of the notes agents and admins left behind that name a catalogue
    # problem ("wrong author linked", "left unchanged", "worth reviewing separately").
    # Before agents could file corrections, such findings were only noted, so the backlog
    # holds problems nobody fixed. The export feeds the findings_backlog triage prompt.
    #
    # Nothing here writes: it reads five note columns and the books they point at.
    class FindingsBacklog
      # One case-insensitive pattern, kept to constructs that mean the same in Ruby and
      # PostgreSQL (no \b, no lookaround), so the database filters with `~*` and Ruby can
      # check the same text. Broad on purpose: the triage agent decides what is real.
      # queue-runner/src/queue_runner/findings.py repeats this pattern for the Codex
      # session export; change the two together.
      PATTERN = [
        "wrong (author|editor|person|year|title|edition|isbn|book)",
        "(author|editor|translator).{0,30}(wrong|incorrect|should be|is not|not the)",
        "misspell|misspelt|typo",
        "incorrect|wrong|erroneous|misattribut",
        "different person|belongs? to a different",
        "duplicate (record|book|author|entry)|two records",
        "(collection|omnibus).{0,40}(volume|part)|(volume|part).{0,40}(collection|omnibus)",
        "description.{0,40}(wrong|incorrect|error|states|says|claims)",
        "contradict|mismatch|does not match|doesn't match|conflict|namesake",
        "worth reviewing|review separately|reviewed separately|left unchanged|not changed|did not change|didn't change"
      ].join("|").freeze

      # [table, model, note column, how the row reaches its record, rows to read]
      # A merged duplicate's resolution_note is the merge rationale, never an unfixed finding.
      ALL = ->(model) { model.all }
      SOURCES = [
        ["enrichment_requests", ::EnrichmentRequest, :note, :enrichable, ALL],
        ["corrections", ::Correction, :resolution_notes, :correctable, ALL],
        ["duplicate_candidates", ::DuplicateCandidate, :resolution_note, :duplicate, ->(model) { model.where.not(status: :merged) }],
        ["duplicate_candidates", ::DuplicateCandidate, :needs_human_reason, :duplicate, ALL],
        ["match_decisions", ::MatchDecision, :needs_human_reason, :subject, ALL]
      ].freeze

      def self.each_line(&block) = new.each_line(&block)

      def each_line
        return enum_for(:each_line) unless block_given?

        SOURCES.each do |source, model, column, link, rows|
          rows.call(model).where("#{model.table_name}.#{column} ~* ?", PATTERN).find_each do |row|
            book_id, author_id = locate(row, link)
            next unless book_id

            yield({source: "#{source}.#{column}", id: row.id, book_id: book_id, author_id: author_id,
                   note: row[column], at: row.updated_at&.iso8601})
          end
        end
      end

      private

      # [book_id, author_id] for the row's record, or nil when it is gone or is neither a
      # book nor an author. An author maps to one of its books; none, no row.
      def locate(row, link)
        case link
        when :duplicate then from_record(row.item_type, row.item_a_id) || from_record(row.item_type, row.item_b_id)
        when :subject then from_record(row.subject_type, row.subject_id) || from_record(row.record_type, row.record_id)
        else from_record(row.public_send(:"#{link}_type"), row.public_send(:"#{link}_id"))
        end
      end

      def from_record(type, id)
        case type
        when "Books::Book"
          [id, nil] if ::Books::Book.exists?(id)
        when "Books::Author"
          book_id = ::Books::BookAuthor.where(author_id: id).limit(1).pick(:book_id)
          [book_id, id] if book_id && ::Books::Author.exists?(id)
        end
      end
    end
  end
end
