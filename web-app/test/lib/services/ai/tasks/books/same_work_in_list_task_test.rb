require "test_helper"

module Services
  module Ai
    module Tasks
      module Books
        class SameWorkInListTaskTest < ActiveSupport::TestCase
          setup do
            @lines = ["Mrs Dalloway", "Orlando", "To the Lighthouse"]
            @task = SameWorkInListTask.new(incoming: "La Signora Dalloway | 1925", author_names: ["Virginia Woolf"], book_lines: @lines)
          end

          def answer(**parsed) = @task.send(:process_and_persist, {parsed: parsed})

          test "runs on the fast role with json mode and needs no parent" do
            assert_equal :fast, @task.send(:task_role)
            assert_equal({type: "json_object"}, @task.send(:response_format))
            assert_nothing_raised { @task.send(:validate_parent!) }
          end

          test "the prompt holds the incoming line, the author names and the numbered list" do
            prompt = @task.send(:user_prompt)

            assert_includes prompt, "La Signora Dalloway | 1925"
            assert_includes prompt, "Virginia Woolf"
            assert_includes prompt, "1. Mrs Dalloway"
            assert_includes prompt, "3. To the Lighthouse"
          end

          test "the system message says a later collection is not the book it is named after, and to doubt a subtitle and far-apart years" do
            system = @task.send(:system_message)

            assert_includes system, "- a book and its sequel;\n- a later collection, companion or spin-off that is named after a book"
            assert_includes system, "name the original work of the incoming book and the original work of the book in the list to yourself. They must be the same work."
            assert_includes system, "never match on a subtitle alone"
            assert_includes system, "more than a few years apart are a reason to doubt"
            assert_not_includes system, "name the original work to yourself."
          end

          test "a number in range succeeds" do
            result = answer(number: 1, confidence: "high", reason: "Mrs Dalloway")

            assert result.success?
            assert_equal({number: 1, confidence: "high", reason: "Mrs Dalloway"}, result.data)
          end

          test "a null number succeeds with any confidence" do
            %w[high medium low].each do |confidence|
              result = answer(number: nil, confidence: confidence, reason: "new")

              assert result.success?
              assert_nil result.data[:number]
            end
          end

          test "a Hash answer with string keys is read too" do
            result = @task.send(:process_and_persist, {parsed: {"number" => 2, "confidence" => "low", "reason" => "x"}})

            assert_equal 2, result.data[:number]
          end

          test "number 0 fails" do
            refute answer(number: 0, confidence: "high", reason: "").success?
          end

          test "a number past the end fails" do
            refute answer(number: 4, confidence: "high", reason: "").success?
          end

          test "a number that is not an Integer fails" do
            ["2", 2.0].each do |number|
              refute answer(number: number, confidence: "high", reason: "").success?, "for #{number.inspect}"
            end
          end

          test "an unknown confidence fails" do
            result = answer(number: 1, confidence: "sure", reason: "")

            refute result.success?
            assert_match(/confidence/, result.error)
          end

          test "the schema has number (nullable), confidence and reason" do
            schema = SameWorkInListTask::ResponseSchema.to_json_schema

            assert_equal %w[number confidence reason], schema[:properties].keys.map(&:to_s)
            assert_includes Array(schema[:properties][:number][:type]).map(&:to_s), "null"
          end
        end
      end
    end
  end
end
