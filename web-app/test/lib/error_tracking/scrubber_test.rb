# frozen_string_literal: true

require "test_helper"
require Rails.root.join("lib/error_tracking/scrubber").to_s

module ErrorTracking
  class ScrubberTest < ActiveSupport::TestCase
    test "masks email addresses" do
      assert_equal ["No such customer: [email]"], scrub(["No such customer: jane.doe+x@example.co.uk"])
    end

    test "masks an email address wrapped in punctuation" do
      assert_equal ['<[email]>, "[email]" (email)=([email])'],
        scrub(['<a@b.org>, "c@d.com" (email)=(e@f.net)'])
    end

    test "keeps every line of an ordinary message" do
      assert_equal ["one\ntwo"], scrub(["one\ntwo"])
    end

    # ActionView::Template::Error copies its cause's message, row values included,
    # so cutting only the database error's own message would leak them.
    test "keeps only the first line of every message when the chain has a database error" do
      detail = "PG::UniqueViolation: ERROR:  duplicate key\nDETAIL:  Key (name)=(Jane) already exists."

      assert_equal ["PG::UniqueViolation: ERROR:  duplicate key"] * 2, scrub([detail, detail], database: true)
    end

    test "survives nil, empty and invalid UTF-8 messages" do
      result = scrub([nil, "", "bad \xFF byte a@b.org"])

      assert_equal ["", ""], result.first(2)
      assert result.last.valid_encoding?
      assert_includes result.last, "[email]"
    end

    test "survives nil and empty messages from a database error" do
      assert_equal ["", ""], scrub([nil, ""], database: true)
    end

    private

    def scrub(messages, database: false) = Scrubber.scrub(messages, database: database)
  end
end
