require "test_helper"

module Services
  module Corrections
    class QueueTest < ActiveSupport::TestCase
      setup do
        @admin = users(:admin_user)
      end

      test "claims pending corrections for the domain only" do
        album = ::Correction.create!(correctable: music_albums(:dark_side_of_the_moon), notes: "Wrong year")

        result = Queue.claim(user: @admin, limit: 25, domain: :books)

        assert result.success?
        ids = result.data[:items].map(&:id)
        assert_not_includes ids, album.id
        assert_includes ids, corrections(:war_and_peace_pending).id
        assert_equal ::Correction.pending.where(correctable_type: "Books::Book").count, result.data[:remaining] + ids.size
      end

      test "never hands out needs_human" do
        result = Queue.claim(user: @admin, limit: 25, domain: :books)

        assert_not_includes result.data[:items].map(&:id), corrections(:war_and_peace_needs_human).id
        assert_predicate corrections(:war_and_peace_needs_human).reload, :needs_human?
      end

      test "gives up on a correction claimed 3 times" do
        correction = corrections(:war_and_peace_pending)
        correction.update_columns(claims: 3, lease_token: "old", lease_expires_at: 1.hour.ago)

        Queue.claim(user: @admin, limit: 25, domain: :books)

        correction.reload
        assert_predicate correction, :needs_human?
        assert_equal Queue::ABANDONED, correction.resolution_notes
        assert_equal "abandoned by agents", correction.resolution_notes
        assert_nil correction.lease_token
        assert_nil correction.lease_expires_at
      end
    end
  end
end
