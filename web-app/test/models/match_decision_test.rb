require "test_helper"

# == Schema Information
#
# Table name: match_decisions
#
#  id                 :bigint           not null, primary key
#  candidates         :jsonb            not null
#  claims             :integer          default(0), not null
#  confidence         :integer          not null
#  decided_by         :integer          not null
#  finder             :string           not null
#  lease_expires_at   :datetime
#  lease_token        :string
#  needs_human_at     :datetime
#  needs_human_reason :text
#  needs_review       :boolean          default(FALSE), not null
#  outcome            :integer          not null
#  query              :jsonb            not null
#  reason             :text
#  record_type        :string
#  review_note        :text
#  reviewed_at        :datetime
#  reviewed_via       :integer
#  selected_index     :integer
#  sources_failed     :string           default([]), not null, is an Array
#  subject_type       :string
#  verdict            :integer
#  verify             :boolean          default(FALSE), not null
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  ai_chat_id         :bigint
#  claimed_by_id      :bigint
#  record_id          :bigint
#  reviewed_by_id     :bigint
#  subject_id         :bigint
#
# Indexes
#
#  index_match_decisions_on_ai_chat_id                    (ai_chat_id)
#  index_match_decisions_on_claimed_by_id                 (claimed_by_id)
#  index_match_decisions_on_created_at                    (created_at)
#  index_match_decisions_on_finder                        (finder)
#  index_match_decisions_on_needs_review_and_reviewed_at  (needs_review,reviewed_at)
#  index_match_decisions_on_record                        (record_type,record_id)
#  index_match_decisions_on_reviewed_by_id                (reviewed_by_id)
#  index_match_decisions_on_subject                       (subject_type,subject_id)
#
# Foreign Keys
#
#  fk_rails_...  (ai_chat_id => ai_chats.id) ON DELETE => nullify
#  fk_rails_...  (claimed_by_id => users.id) ON DELETE => nullify
#  fk_rails_...  (reviewed_by_id => users.id) ON DELETE => nullify
#
class MatchDecisionTest < ActiveSupport::TestCase
  def setup
    @book = books_books(:war_and_peace)
  end

  test "is valid with a finder, outcome, confidence and decided_by and no record" do
    decision = MatchDecision.new(
      finder: "DataImporters::Books::Book::Finder",
      outcome: :unmatched, confidence: :high, decided_by: :rule, reason: "no candidates"
    )

    assert decision.valid?
  end

  test "requires a finder" do
    decision = MatchDecision.new(outcome: :matched, confidence: :certain, decided_by: :identifier)

    assert_not decision.valid?
    assert_includes decision.errors[:finder], "can't be blank"
  end

  test "records a polymorphic record and subject" do
    item = list_items(:music_albums_item)
    decision = MatchDecision.create!(
      finder: "DataImporters::Books::Book::Finder", record: @book, subject: item,
      outcome: :matched, confidence: :certain, decided_by: :identifier
    )

    assert_equal @book, decision.reload.record
    assert_equal item, decision.subject
  end

  test "decided_by predicates are prefixed" do
    decision = MatchDecision.new(finder: "F", outcome: :matched, confidence: :high, decided_by: :ai)

    assert decision.decided_by_ai?
    assert_not decision.decided_by_rule?
  end

  test "needing_review returns only unreviewed rows flagged for review, newest first" do
    old = MatchDecision.create!(finder: "F", outcome: :unmatched, confidence: :low, decided_by: :ai, needs_review: true, created_at: 2.days.ago)
    newer = MatchDecision.create!(finder: "F", outcome: :unmatched, confidence: :low, decided_by: :ai, needs_review: true, created_at: 1.day.ago)
    MatchDecision.create!(finder: "F", outcome: :matched, confidence: :high, decided_by: :rule, needs_review: false)
    reviewed = MatchDecision.create!(finder: "F", outcome: :unmatched, confidence: :low, decided_by: :ai, needs_review: true)
    reviewed.review!(by: users(:admin_user), note: "fine")

    assert_equal [newer, old], MatchDecision.for_finder("F").needing_review.newest_first.to_a
  end

  test "review! stamps who, when and the note" do
    decision = MatchDecision.create!(finder: "F", outcome: :unmatched, confidence: :low, decided_by: :fallback, needs_review: true)

    decision.review!(by: users(:admin_user), note: "checked")

    decision.reload
    assert_equal users(:admin_user), decision.reviewed_by
    assert_not_nil decision.reviewed_at
    assert_equal "checked", decision.review_note
  end

  test "review! records the surface it came through when Current names one" do
    decision = MatchDecision.create!(finder: "F", outcome: :unmatched, confidence: :low, decided_by: :fallback, needs_review: true)

    Current.set(acting_user: users(:admin_user), acting_via: "api") { decision.review!(by: users(:admin_user)) }

    assert decision.reload.reviewed_via_api?
  end

  test "review! leaves reviewed_via nil outside a request" do
    decision = MatchDecision.create!(finder: "F", outcome: :unmatched, confidence: :low, decided_by: :fallback, needs_review: true)

    decision.review!(by: users(:admin_user))

    assert_nil decision.reload.reviewed_via
  end

  test "destroying the record nullifies the decision's record link" do
    game = games_games(:half_life_2)
    RankedItem.where(item: game).destroy_all
    decision = MatchDecision.create!(finder: "F", record: game, outcome: :matched, confidence: :certain, decided_by: :identifier)

    game.destroy!

    assert_nil decision.reload.record_id
  end

  test "destroying the reviewing user nullifies reviewed_by" do
    user = User.create!(email: "reviewer-#{SecureRandom.hex(4)}@example.com", display_name: "R", name: "R")
    decision = MatchDecision.create!(finder: "F", outcome: :unmatched, confidence: :low, decided_by: :ai, needs_review: true)
    decision.review!(by: user)

    user.destroy!

    assert_nil decision.reload.reviewed_by_id
  end

  test "selected_candidate is the candidate selected_index names, counting from one" do
    decision = MatchDecision.new(finder: "X", candidates: [{"external_key" => "a"}, {"external_key" => "b"}], selected_index: 2)
    assert_equal "b", decision.selected_candidate["external_key"]

    decision.selected_index = nil
    assert_nil decision.selected_candidate

    decision.selected_index = 0
    assert_nil decision.selected_candidate
  end

  test "verdict is unset until a person rejects the decision" do
    decision = MatchDecision.create!(finder: "X", outcome: :matched, confidence: :high, decided_by: :rule)
    assert_nil decision.verdict

    decision.update!(verdict: :rejected)
    assert decision.reload.verdict_rejected?
    assert_includes MatchDecision.verdict_rejected, decision
  end
  test "held? is true only for an open decision under a live lease" do
    open = MatchDecision.create!(finder: "X", outcome: :matched, confidence: :high, decided_by: :ai,
      needs_review: true, lease_expires_at: 1.hour.from_now)
    assert_predicate open, :held?

    open.update!(lease_expires_at: 1.minute.ago)
    assert_not_predicate open, :held?

    open.update!(lease_expires_at: 1.hour.from_now)
    open.review!(by: users(:admin_user))
    assert_not_predicate open, :held?
  end

  test "needs_person? needs an open decision with needs_human_at set" do
    decision = MatchDecision.create!(finder: "X", outcome: :matched, confidence: :high, decided_by: :ai,
      needs_review: true, needs_human_at: Time.current)
    assert_predicate decision, :needs_person?
    assert_includes MatchDecision.needing_a_person, decision

    decision.review!(by: users(:admin_user))
    assert_not_predicate decision, :needs_person?
    assert_not_includes MatchDecision.needing_a_person, decision
  end
end
