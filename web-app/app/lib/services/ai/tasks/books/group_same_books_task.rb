module Services
  module Ai
    module Tasks
      module Books
        # One structured call over every book we hold by one author: which records are the same work?
        # Most duplicates are translations held as separate records, so the model is asked to translate
        # titles and use what it knows of the author. A long list is sent whole each time; `focus`
        # (a Range of line numbers) narrows which groups the model reports.
        class GroupSameBooksTask < BaseTask
          include GroupedAnswer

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
              - a collection whose contents the author fixed and published under one title (Dubliners, Ficciones) and its translation.
              Not the same work:
              - a collection, omnibus or box set and a work inside it;
              - one volume, part or issue and another, or the whole; check the volume numbers. The translation of a first volume may carry its own title: it is still only that volume;
              - a single story, poem or play and the collection named after it. "X", "X and Other Stories" and "X, followed by three novellas" are different books, in any language;
              - two collections, anthologies or "complete works" that only have similar titles. "X and Other Stories" in two languages usually holds two different selections: group them only when you know the contents are the same;
              - an adaptation, graphic novel, study guide, summary or abridgement and its source;
              - a book and its sequel.
              Years and subtitles in this catalogue are sometimes wrong, so a different year alone does not make a different work, and the same year alone proves nothing.
              The hints are evidence, not proof: an ISBN is sometimes on the wrong book, and an alternate title is sometimes another book's.
              Before you group a translated title, name the original work to yourself. If you cannot, or two originals are possible, do not guess: leave the book out, or give the group "low".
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
            grouped_result(Array(provider_response[:parsed][:groups]), book_lines.size) { |group| {reason: value(group, :reason).to_s} }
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
