module Services
  module Ai
    module Tasks
      module Books
        # One structured call before a book is created: is the incoming book the same work as one of the
        # books we already hold by its author? The answer is the number of that book, or null.
        class SameWorkInListTask < BaseTask
          VALID_CONFIDENCE = GroupedAnswer::VALID_CONFIDENCE

          attr_reader :incoming, :author_names, :book_lines

          def initialize(incoming:, author_names:, book_lines:, parent: nil, provider: nil, model: nil)
            @incoming = incoming
            @author_names = author_names
            @book_lines = book_lines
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
              You are checking a book catalogue before a new record is added. You are given one incoming book and the numbered list of every book we already hold by its author. Say which book in the list, if any, is the same work as the incoming one.
              The list and the incoming title may be in different languages. Translate the titles and use what you know of this author's works: a translation and its original are the same work, even when the translated title is nothing like the original.
              Same work: a translation, a retitled edition, another spelling or transliteration, the same title with and without a descriptive subtitle.
              Not the same work:
              - a collection, omnibus or box set and a work inside it;
              - one volume, part or issue and another, or the whole. The translation of a first volume may carry its own title: it is still only that volume;
              - a single story, poem or play and the collection named after it;
              - two collections or anthologies that only have similar titles;
              - an adaptation, graphic novel, study guide, summary or abridgement and its source;
              - a book and its sequel;
              - a later collection, companion or spin-off that is named after a book ("X: The Second Collection", "A New X Book", an omnibus of the series) and that book.
              Most incoming books are new: answer null unless one book in the list is the same work.
              Before you answer with a number, name the original work of the incoming book and the original work of the book in the list to yourself. They must be the same work. If you cannot name both, or two books in the list could be it, answer null or give "low".
              Go by the titles and what you know of the works. A subtitle in the list is sometimes wrong or belongs to another work, so never match on a subtitle alone. First publication years more than a few years apart are a reason to doubt.
              A wrong match puts a reader's book on the wrong record. Give "high" only when you know it is the same work, "medium" when it is likely, "low" when you are guessing. Give a one-sentence reason naming the original title.
            SYSTEM
          end

          def user_prompt
            lines = ["Author: #{author_names.join("; ")}", "", "Incoming book: #{incoming}", "", "Books we hold:"]
            book_lines.each_with_index { |line, index| lines << "#{index + 1}. #{line}" }
            lines << ""
            lines << "Answer with the number of the book that is the same work as the incoming book, or null, with a confidence and a reason."
            lines.join("\n")
          end

          def response_format = {type: "json_object"}

          def response_schema
            ResponseSchema
          end

          def process_and_persist(provider_response)
            parsed = provider_response[:parsed]
            number = value(parsed, :number)
            confidence = value(parsed, :confidence)
            return failure("Unexpected confidence value: #{confidence.inspect}") unless VALID_CONFIDENCE.include?(confidence)
            return failure("Unexpected book number: #{number.inspect}") unless number.nil? || in_range?(number)

            Services::Ai::Result.new(success: true, data: {number: number, confidence: confidence, reason: value(parsed, :reason).to_s}, ai_chat: chat)
          end

          def in_range?(number) = number.is_a?(Integer) && number.between?(1, book_lines.size)

          # A parsed answer may be a struct (the schema) or a Hash.
          def value(answer, key)
            answer.respond_to?(key) ? answer.public_send(key) : (answer[key] || answer[key.to_s])
          end

          def failure(message)
            Services::Ai::Result.new(success: false, error: message, ai_chat: chat)
          end

          class ResponseSchema < OpenAI::BaseModel
            required :number, Integer, nil?: true, doc: "Number of the book that is the same work, or null when none is"
            required :confidence, String, doc: "high, medium or low"
            required :reason, String, doc: "One sentence naming the original title"
          end
        end
      end
    end
  end
end
