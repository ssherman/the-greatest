# frozen_string_literal: true

module ErrorTracking
  # Takes personal data out of exception messages before they leave the server.
  # Everything else Sentry collects is switched off in ErrorTracking.start; a
  # message is free text, so it has to be cleaned instead.
  module Scrubber
    EMAIL = /[^\s@"'<>()\[\],;:=]+@[^\s@"'<>()\[\],;:=]+\.[a-z]{2,}/i

    # `messages` is one exception chain. `database: true` means some exception in
    # it came from the database: Postgres puts row values on the lines after the
    # first, and ActionView::Template::Error copies its cause's message, so every
    # message in the chain is cut, not only the database error's own.
    def self.scrub(messages, database:)
      messages.map do |message|
        text = message.to_s.scrub("?")
        text = text.lines.first.to_s.chomp if database
        text.gsub(EMAIL, "[email]")
      end
    end
  end
end
