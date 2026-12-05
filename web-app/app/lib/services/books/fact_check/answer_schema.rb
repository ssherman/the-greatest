# frozen_string_literal: true

module Services
  module Books
    module FactCheck
      # What an agent submits for a fact check: one verdict per field.
      class AnswerSchema < OpenAI::BaseModel
        class YearCheck < OpenAI::BaseModel
          required :verdict, String, doc: "confirmed, corrected or unsure"
          required :value, Integer, nil?: true, doc: "The year the work was first published, or null when unknown"
          required :confidence, String, doc: "high, medium or low"
          required :sources, OpenAI::ArrayOf[String], doc: "URLs of the sources read for this field"
        end

        class TextCheck < OpenAI::BaseModel
          required :verdict, String, doc: "confirmed, corrected or unsure"
          required :value, String, nil?: true, doc: "The value, or null when there is none"
          required :confidence, String, doc: "high, medium or low"
          required :sources, OpenAI::ArrayOf[String], doc: "URLs of the sources read for this field"
        end

        class Fields < OpenAI::BaseModel
          required :first_published_year, YearCheck
          required :original_language, TextCheck
          required :title, TextCheck
          required :subtitle, TextCheck
        end

        required :recognized, OpenAI::Boolean, doc: "false when the book cannot be identified"
        required :fields, Fields
        required :note, String, nil?: true, doc: "Anything the reviewer should know"
      end
    end
  end
end
