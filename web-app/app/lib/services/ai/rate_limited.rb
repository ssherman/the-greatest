module Services
  module Ai
    # Raised by a provider strategy when the provider answered 429. Lets a task
    # tell "the AI could not answer right now" apart from any other failure.
    class RateLimited < StandardError; end
  end
end
