module Services
  module Ai
    module Tasks
      module Books
        # One structured call over every book we hold by one author: which records are the same work?
        # Most duplicates are translations held as separate records, so the model is asked to translate
        # titles and use what it knows of the author. A long list is sent whole each time; `focus`
        # (a Range of line numbers) narrows which groups the model reports.
        class GroupSameBooksTask < BaseTask
          VALID_CONFIDENCE = %w[high medium low].freeze

          attr_reader :author_names, :book_lines, :hint_lines, :focus

          def initialize(author_names:, book_lines:, hint_lines:, focus: nil, parent: nil, provider: nil, model: nil)
            @author_names = author_names
            @book_lines = book_lines
            @hint_lines = hint_lines
            @focus = focus
            super(parent: parent, provider: provider, model: model)
          end

          private

          def validate_parent!
          end

          def task_provider = :openai

          def task_role = :fast

          def temperature = 1.0

          def chat_type = :analysis

          def system_message
            <<~SYSTEM
              You are finding duplicate records in a book catalogue. You are given the numbered list of every book we hold by one author. Group the records that are the same work.
              The list mixes languages. Translate each title and use what you know of this author's works: a translation and its original are the same work, even when the translated title is nothing like the original.
              Same work:
              - a translation, a retitled edition, another spelling or transliteration;
              - the same title with and without a descriptive subtitle;
              - a collection the author fixed (Dubliners, Ficciones) and its translation.
              Not the same work:
              - a collection, omnibus or box set and a work inside it;
              - one volume, part or issue and another, or the whole; check the volume numbers;
              - different selections ("Selected Stories", "Best Of") whose contents are not known to match;
              - an adaptation, graphic novel, study guide, summary or abridgement and its source;
              - a book and its sequel.
              Years and subtitles in this catalogue are sometimes wrong, so a different year alone does not make a different work, and the same year alone proves nothing.
              The hints are evidence, not proof: an ISBN is sometimes on the wrong book, and an alternate title is sometimes another book's.
              Leave a book out of every group when it has no duplicate. Most have none.
              Give each group a confidence: "high" when you know it is the same work, "medium" when it is likely, "low" when you are guessing. Give a one-sentence reason naming the original title.
            SYSTEM
          end

          def user_prompt
            lines = ["Author: #{author_names.join("; ")}", "", "Books:"]
            book_lines.each_with_index { |line, index| lines << "#{index + 1}. #{line}" }
            if hint_lines.any?
              lines << ""
              lines << "Hints:"
              lines.concat(hint_lines)
            end
            lines << ""
            if focus
              lines << "Report only groups holding at least one of books #{focus.first} to #{focus.last}; the other books are there for comparison."
            end
            lines << "Answer with groups (each with its members' numbers, a confidence and a reason)."
            lines.join("\n")
          end

          def response_format = {type: "json_object"}

          def response_schema
            ResponseSchema
          end

          def process_and_persist(provider_response)
            groups = Array(provider_response[:parsed][:groups])
            invalid = groups.map { |group| value(group, :confidence) }.reject { |confidence| VALID_CONFIDENCE.include?(confidence) }
            return failure("Unexpected confidence value: #{invalid.first.inspect}") if invalid.any?

            Services::Ai::Result.new(success: true, data: {groups: clean(groups)}, ai_chat: chat)
          end

          # Members in range, each in at most one group (the first that names it), groups of two or more.
          def clean(groups)
            taken = Set.new
            groups.filter_map do |group|
              members = Array(value(group, :members)).select { |m| m.is_a?(Integer) && m.between?(1, book_lines.size) }
                .uniq.sort.reject { |m| taken.include?(m) }
              next if members.size < 2

              taken.merge(members)
              {members: members, confidence: value(group, :confidence), reason: value(group, :reason).to_s}
            end
          end

          def value(group, key)
            group.respond_to?(key) ? group.public_send(key) : (group[key] || group[key.to_s])
          end

          def failure(message)
            Services::Ai::Result.new(success: false, error: message, ai_chat: chat)
          end

          class Group < OpenAI::BaseModel
            required :members, OpenAI::ArrayOf[Integer], doc: "Numbers of the records that are one and the same work"
            required :confidence, String, doc: "high, medium or low"
            required :reason, String, doc: "One sentence naming the original title"
          end

          class ResponseSchema < OpenAI::BaseModel
            required :groups, OpenAI::ArrayOf[Group], doc: "Groups of records that are the same work; empty when there are no duplicates"
          end
        end
      end
    end
  end
end
