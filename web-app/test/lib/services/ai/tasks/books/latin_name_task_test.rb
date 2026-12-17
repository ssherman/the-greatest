require "test_helper"

module Services
  module Ai
    module Tasks
      module Books
        class LatinNameTaskTest < ActiveSupport::TestCase
          setup do
            @titles = (1..12).map { |n| "Title #{n}" }
            @task = LatinNameTask.new(author_name: "Сара Вайнман", titles: @titles)
          end

          def answer(name, confidence = "high")
            @task.send(:process_and_persist, {parsed: {latin_name: name, confidence: confidence}})
          end

          test "runs on the fast role and needs no parent" do
            assert_equal :fast, @task.send(:task_role)
            assert_equal :openai, @task.send(:task_provider)
            assert_equal({type: "json_object"}, @task.send(:response_format))
            assert_nil @task.send(:validate_parent!)
          end

          test "the prompt holds the name and only the first ten titles" do
            prompt = @task.send(:user_prompt)

            assert_includes prompt, "Сара Вайнман"
            assert_includes prompt, "Title 10"
            refute_includes prompt, "Title 11"
          end

          test "the system message asks for the usual English spelling and forbids guessing" do
            message = @task.send(:system_message)

            assert_match(/usually published/, message)
            assert_match(/transliteration/, message)
            assert_match(/null/, message)
          end

          test "a confident Latin answer is returned" do
            result = answer("  Sarah   Weinman ")

            assert result.success?
            assert_equal "Sarah Weinman", result.data[:name]
          end

          test "medium confidence is usable, low confidence gives nil" do
            assert_equal "Sarah Weinman", answer("Sarah Weinman", "medium").data[:name]
            assert_nil answer("Sarah Weinman", "low").data[:name]
          end

          test "a blank or null answer gives nil" do
            assert_nil answer(nil).data[:name]
            assert_nil answer("  ").data[:name]
          end

          test "an answer with no Latin letter gives nil" do
            assert_nil answer("Сара Вайнман").data[:name]
          end

          test "an unknown confidence is a failure" do
            result = answer("Sarah Weinman", "certain")

            refute result.success?
            assert_match(/confidence/, result.error)
          end

          test "the response schema has latin_name and confidence" do
            assert_equal %w[latin_name confidence], LatinNameTask::ResponseSchema.to_json_schema[:properties].keys.map(&:to_s)
          end
        end
      end
    end
  end
end
