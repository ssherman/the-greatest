# frozen_string_literal: true

module Services
  module Books
    module AuthorDuplicates
      # Stops the checks while many are failing, so a dead key or a retired model does not burn through
      # thousands of authors an hour, each attempt writing an ai_chats row. An author whose check failed
      # keeps its attempted_at, so recent attempts are the failures. A check that is running also has
      # one; at most 4 do (the capsule's threads), so they barely move the count. While it is on, the
      # scheduler queues nothing and queued jobs skip their author, which stays due.
      module FailureBrake
        LIMIT = 20
        WINDOW = 1.hour

        module_function

        def recent_failures
          ::Books::AuthorDuplicateCheck.where(attempted_at: WINDOW.ago..).count
        end

        def on? = recent_failures >= LIMIT
      end
    end
  end
end
