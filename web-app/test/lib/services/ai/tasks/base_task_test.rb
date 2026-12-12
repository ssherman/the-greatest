require "test_helper"

module Services
  module Ai
    module Tasks
      class BaseTaskTest < ActiveSupport::TestCase
        def setup
          @artist = music_artists(:david_bowie)

          # Mock the AI provider strategy
          @mock_strategy = mock
          @mock_strategy.stubs(:send_message!).returns(mock_provider_response)
          @mock_strategy.stubs(:provider_key).returns("openai")
          @mock_strategy.stubs(:default_model).returns("gpt-4o")
          @mock_strategy.stubs(:capabilities).returns([:json_mode, :json_schema])

          # Stub the provider strategy creation
          Services::Ai::Providers::OpenaiStrategy.stubs(:new).returns(@mock_strategy)

          # Create the task after mocking
          @task = Music::ArtistDescriptionTask.new(parent: @artist)
        end

        test "should initialize with parent" do
          assert_equal @artist, @task.send(:parent)
        end

        test "should have default temperature" do
          assert_equal 1.0, @task.send(:temperature)
        end

        test "model comes from the task role when none is given" do
          assert_equal "gpt-6-sol", @task.instance_variable_get(:@model)
        end

        test "an explicit model beats the role" do
          task = Music::ArtistDescriptionTask.new(parent: @artist, model: "gpt-4o")
          assert_equal "gpt-4o", task.instance_variable_get(:@model)
        end

        class UnknownRoleTask < BaseTask
          private

          def task_role = :nope

          def user_prompt = "irrelevant"
        end

        test "an unknown role raises at construction" do
          assert_raises(Services::Ai::Roles::UnknownRole) { UnknownRoleTask.new(parent: @artist) }
        end

        test "should_create_provider_strategy_correctly" do
          # Test that the correct provider strategy is created
          Services::Ai::Providers::OpenaiStrategy.expects(:new).returns(@mock_strategy)
          Music::ArtistDescriptionTask.new(parent: @artist)
        end

        test "should_call_provider_with_correct_parameters" do
          # Mock the chat creation
          mock_chat = mock
          mock_chat.stubs(:save!).returns(true)
          mock_chat.stubs(:messages).returns([])
          mock_chat.stubs(:model).returns("gpt-4o")
          mock_chat.stubs(:provider_key).returns("openai")
          mock_chat.stubs(:temperature).returns(0.2)
          mock_chat.stubs(:raw_responses).returns([])
          mock_chat.stubs(:parameters=)
          AiChat.stubs(:create!).returns(mock_chat)

          # Expect the provider to be called with correct parameters
          @mock_strategy.expects(:send_message!).with(
            ai_chat: mock_chat,
            content: kind_of(String),
            response_format: {type: "json_object"},
            schema: Music::ArtistDescriptionTask::ResponseSchema,
            reasoning: nil,
            tools: [],
            force_tool: false
          ).returns(mock_provider_response)

          @task.call
        end

        test "should_handle_chat_save_errors" do
          # Mock the chat creation to fail
          AiChat.stubs(:create!).raises(ActiveRecord::RecordInvalid.new(AiChat.new))

          result = @task.call

          refute result.success?
          assert_includes result.error, "Validation failed"
        end

        test "a provider failure after the chat is created still returns that chat on the result" do
          mock_chat = mock
          mock_chat.stubs(:save!).returns(true)
          mock_chat.stubs(:messages).returns([])
          mock_chat.stubs(:model).returns("gpt-4o")
          mock_chat.stubs(:provider_key).returns("openai")
          mock_chat.stubs(:temperature).returns(0.2)
          mock_chat.stubs(:raw_responses).returns([])
          mock_chat.stubs(:parameters=)
          AiChat.stubs(:create!).returns(mock_chat)
          @mock_strategy.stubs(:send_message!).raises(StandardError, "provider down")

          result = @task.call

          refute result.success?
          assert_equal "provider down", result.error
          assert_equal mock_chat, result.ai_chat
        end

        test "a rate-limited provider returns a failed result marked rate_limited" do
          mock_chat = mock
          mock_chat.stubs(:save!).returns(true)
          mock_chat.stubs(:messages).returns([])
          mock_chat.stubs(:model).returns("gpt-4o")
          mock_chat.stubs(:provider_key).returns("openai")
          mock_chat.stubs(:temperature).returns(0.2)
          mock_chat.stubs(:raw_responses).returns([])
          mock_chat.stubs(:parameters=)
          AiChat.stubs(:create!).returns(mock_chat)
          @mock_strategy.stubs(:send_message!).raises(Services::Ai::RateLimited, "status=429")

          result = @task.call

          assert_equal [false, true, "status=429"], [result.success?, result.rate_limited?, result.error]
        end

        test "any other provider failure is not marked rate_limited" do
          mock_chat = mock
          mock_chat.stubs(:save!).returns(true)
          mock_chat.stubs(:messages).returns([])
          mock_chat.stubs(:model).returns("gpt-4o")
          mock_chat.stubs(:provider_key).returns("openai")
          mock_chat.stubs(:temperature).returns(0.2)
          mock_chat.stubs(:raw_responses).returns([])
          mock_chat.stubs(:parameters=)
          AiChat.stubs(:create!).returns(mock_chat)
          @mock_strategy.stubs(:send_message!).raises(StandardError, "provider down")

          assert_equal false, @task.call.rate_limited?
        end

        test "should_build_messages_correctly" do
          # Mock the provider response
          mock_response = mock_provider_response
          @mock_strategy.stubs(:send_message!).returns(mock_response)

          # Mock the chat creation
          mock_chat = mock
          mock_chat.stubs(:save!).returns(true)
          mock_chat.stubs(:messages).returns([])
          mock_chat.stubs(:model).returns("gpt-4o")
          mock_chat.stubs(:provider_key).returns("openai")
          mock_chat.stubs(:temperature).returns(0.2)
          mock_chat.stubs(:raw_responses).returns([])
          mock_chat.stubs(:parameters=)
          AiChat.stubs(:create!).returns(mock_chat)

          # Capture the messages passed to AiChat.create!
          captured_messages = nil
          AiChat.stubs(:create!).with do |args|
            captured_messages = args[:messages]
            true
          end.returns(mock_chat)

          @task.call

          # The system message is added in create_chat!, user message in add_user_message
          # But since AiChat.create! is only called once, only the system message is present at creation
          assert_equal 1, captured_messages.length
          roles = captured_messages.map { |msg| msg[:role] }
          assert_includes roles, "system"
          system_message = captured_messages.find { |msg| msg[:role] == "system" }
          assert system_message
          assert system_message[:content].present?, "System message should have content"
        end

        test "should_return_successful_result_with_correct_data" do
          # Mock the provider response
          mock_response = mock_provider_response
          @mock_strategy.stubs(:send_message!).returns(mock_response)

          # Mock the chat creation
          mock_chat = mock
          mock_chat.stubs(:save!).returns(true)
          mock_chat.stubs(:messages).returns([])
          mock_chat.stubs(:model).returns("gpt-4o")
          mock_chat.stubs(:provider_key).returns("openai")
          mock_chat.stubs(:temperature).returns(0.2)
          mock_chat.stubs(:raw_responses).returns([])
          mock_chat.stubs(:parameters=)
          AiChat.stubs(:create!).returns(mock_chat)

          result = @task.call

          assert result.success?
          assert_equal mock_response[:parsed], result.data
          assert_equal mock_chat, result.ai_chat
          assert_nil result.error
        end

        test "inlines the JSON schema when the provider cannot enforce one" do
          # OpenAI advertises :json_schema, so this fallback is dead today. It becomes
          # live the moment a provider without that capability is wired up (the
          # Anthropic and Gemini strategies are commented out in base_task.rb).
          @mock_strategy.stubs(:capabilities).returns([:json_mode])
          task = Music::ArtistDescriptionTask.new(parent: @artist)

          prompt = task.send(:user_prompt_with_fallbacks)

          assert_includes prompt, "IMPORTANT: respond with JSON that validates against:"
          assert_includes prompt, Music::ArtistDescriptionTask::ResponseSchema.to_json_schema.to_json
          assert_includes prompt, task.send(:user_prompt)
        end

        private

        def mock_provider_response(data = nil)
          default_data = {
            description: "Innovative English singer-songwriter and actor",
            born_on: "1947-01-08",
            year_died: 2016,
            country: "GB",
            kind: "person"
          }

          final_data = data || default_data

          {
            content: final_data.to_json,
            parsed: final_data,
            id: "chatcmpl-123",
            model: "gpt-4o",
            usage: {prompt_tokens: 10, completion_tokens: 5, total_tokens: 15},
            parameters: {
              model: "gpt-4o",
              temperature: 1.0,
              service_tier: "flex",
              input: "Test prompt"
            }
          }
        end
      end
    end
  end
end
