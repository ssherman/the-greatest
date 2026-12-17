module Services
  module Ai
    module Tasks
      module Books
        # The usual Latin-script spelling of a non-Latin author name (Сара Вайнман is Sarah Weinman). The
        # duplicate check uses it to find the same person filed under an English spelling. The answer is
        # only a search key: low confidence, a blank answer or one with no Latin letter gives nil.
        class LatinNameTask < BaseTask
          VALID_CONFIDENCE = %w[high medium low].freeze
          USABLE_CONFIDENCE = %w[high medium].freeze
          TITLE_LIMIT = 10

          attr_reader :author_name, :titles

          def initialize(author_name:, titles:, parent: nil, provider: nil, model: nil)
            @author_name = author_name
            @titles = Array(titles)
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
              You help match author records in a book catalog. Given an author's name in a non-Latin script and some of their books, give the spelling of that name in the Latin alphabet.
              - Give the spelling the author is usually published under in English-language books.
              - Give a transliteration only when there is no usual English spelling.
              - Use a null latin_name when you are unsure. Never guess, and never name a different person.
              Give confidence: "high" when you are sure of the spelling, "medium" when it is likely, "low" when you are guessing.
            SYSTEM
          end

          def user_prompt
            lines = ["Author: #{author_name}"]
            lines << "Books: #{titles.first(TITLE_LIMIT).join("; ")}" if titles.any?
            lines << ""
            lines << "Answer with the Latin-script name (or null) and a confidence."
            lines.join("\n")
          end

          def response_format = {type: "json_object"}

          def response_schema
            ResponseSchema
          end

          def process_and_persist(provider_response)
            data = provider_response[:parsed]
            confidence = data[:confidence]
            return failure("Unexpected confidence value: #{confidence.inspect}") unless VALID_CONFIDENCE.include?(confidence)

            Services::Ai::Result.new(success: true, data: {name: usable_name(data[:latin_name], confidence)}, ai_chat: chat)
          end

          def usable_name(answer, confidence)
            name = answer.to_s.squish
            return nil if name.empty? || !USABLE_CONFIDENCE.include?(confidence) || !name.match?(/\p{Latin}/)

            name
          end

          def failure(message)
            Services::Ai::Result.new(success: false, error: message, ai_chat: chat)
          end

          class ResponseSchema < OpenAI::BaseModel
            required :latin_name, String, nil?: true, doc: "The usual Latin-script spelling of the name, or null"
            required :confidence, String, doc: "Exactly one of: high, medium, low"
          end
        end
      end
    end
  end
end
