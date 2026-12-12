module Services
  module Ai
    class Result
      attr_reader :success, :data, :error, :ai_chat, :rate_limited

      def initialize(success:, data: nil, error: nil, ai_chat: nil, rate_limited: false)
        @success = success
        @data = data
        @error = error
        @ai_chat = ai_chat
        @rate_limited = rate_limited
      end

      def success? = @success

      def failure? = !@success

      def rate_limited? = @rate_limited

      def ==(other)
        other.is_a?(self.class) &&
          success == other.success &&
          data == other.data &&
          error == other.error &&
          ai_chat == other.ai_chat &&
          rate_limited == other.rate_limited
      end

      def to_s
        "#<#{self.class} success: #{success.inspect}, data: #{data.inspect}, error: #{error.inspect}, ai_chat: #{ai_chat.inspect}, rate_limited: #{rate_limited.inspect}>"
      end
    end
  end
end
