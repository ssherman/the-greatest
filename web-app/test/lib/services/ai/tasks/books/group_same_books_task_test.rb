require "test_helper"

module Services
  module Ai
    module Tasks
      module Books
        class GroupSameBooksTaskTest < ActiveSupport::TestCase
          setup do
            @book_lines = (1..5).map { |n| "Book #{n}" }
            @task = GroupSameBooksTask.new(author_names: ["Virginia Woolf"], book_lines: @book_lines, hint_lines: ["Same Goodreads work: 1, 2"])
          end

          def prompt(task = @task) = task.send(:user_prompt)

          test "runs on the fast role with json mode and needs no parent" do
            assert_equal :fast, @task.send(:task_role)
            assert_equal :openai, @task.send(:task_provider)
            assert_equal({type: "json_object"}, @task.send(:response_format))
          end

          test "the prompt numbers the books, names the author and lists the hints" do
            assert_includes prompt, "Virginia Woolf"
            assert_includes prompt, "1. Book 1"
            assert_includes prompt, "5. Book 5"
            assert_includes prompt, "Same Goodreads work: 1, 2"
          end

          test "the prompt has no hints heading without hints" do
            task = GroupSameBooksTask.new(author_names: ["A"], book_lines: @book_lines, hint_lines: [])

            refute_includes prompt(task), "Hints"
          end

          test "without a focus the prompt asks for every group" do
            refute_includes prompt, "only groups"
          end

          test "with a focus the prompt says to report only groups holding one of those books" do
            lines = (1..250).map { |n| "Book #{n}" }
            task = GroupSameBooksTask.new(author_names: ["A"], book_lines: lines, hint_lines: [], focus: 101..200)

            assert_includes prompt(task), "Report only groups holding at least one of books 101 to 200"
            assert_includes prompt(task), "250. Book 250"
          end

          test "the system message carries the rules" do
            message = @task.send(:system_message)

            assert_includes message, "Translate each title"
            assert_includes message, "Most have none."
          end

          test "keeps valid groups, drops out-of-range, repeated and alone members" do
            response = {parsed: {groups: [
              {members: [2, 1, 9, 1], confidence: "high", reason: "same"},
              {members: [1, 3], confidence: "low", reason: "taken"},
              {members: [4], confidence: "high", reason: "alone"}
            ]}}

            result = @task.send(:process_and_persist, response)

            assert result.success?
            assert_equal [{members: [1, 2], confidence: "high", reason: "same"}], result.data[:groups]
          end

          test "a book named in two groups stays in the first" do
            response = {parsed: {groups: [
              {members: [1, 2], confidence: "high", reason: "a"},
              {members: [2, 3, 4], confidence: "medium", reason: "b"}
            ]}}

            result = @task.send(:process_and_persist, response)

            assert_equal [[1, 2], [3, 4]], result.data[:groups].map { |g| g[:members] }
          end

          test "an unknown confidence is a failure" do
            result = @task.send(:process_and_persist, {parsed: {groups: [{members: [1, 2], confidence: "sure", reason: ""}]}})

            refute result.success?
            assert_match(/confidence/, result.error)
          end

          test "the response schema has groups of members, confidence and reason" do
            assert_equal %w[groups], GroupSameBooksTask::ResponseSchema.to_json_schema[:properties].keys.map(&:to_s)
            assert_equal %w[members confidence reason], GroupSameBooksTask::Group.to_json_schema[:properties].keys.map(&:to_s)
          end
        end
      end
    end
  end
end
