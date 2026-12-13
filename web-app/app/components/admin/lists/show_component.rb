# frozen_string_literal: true

class Admin::Lists::ShowComponent < ViewComponent::Base
  include Admin::ListsHelper

  def initialize(list:, domain_config:)
    @list = list
    @domain_config = domain_config
  end

  # Spec §5: rows the list wizard left unlinked, to be finished later from the
  # wizard's Review step. The rule itself lives in Summary.
  def unlinked_rows_count
    @unlinked_rows_count ||= ::Services::Lists::Wizard::Core::Summary.new(list).unlinked_count
  end

  # Books lists only: spec §9 allows no other change to the music and games pages.
  def show_unlinked_rows?
    list.is_a?(::Books::List) && unlinked_rows_count.positive?
  end

  # Pre-wizard unlinked rows are settled, so the default Flagged filter hides
  # them; the link asks for every row.
  def unlinked_review_path(wizard_link)
    "#{wizard_link.to_s.chomp("/")}/step/review?filter=all"
  end

  # Books lists only: audits, and the prompt that hands one list to an agent.
  def list_audits_supported?
    list.is_a?(::Books::List)
  end

  def list_audit_prompt
    ::Services::AgentPrompts.for_list_audit(list: list)
  end

  # An unapproved books list not waiting on activation after its audit belongs to the
  # intake queue: its prompt works the list from claim to close.
  def unapproved_list_prompt?
    list.is_a?(::Books::List) && list.unapproved? && !list.activate_after_audit
  end

  def unapproved_list_prompt
    ::Services::AgentPrompts.for_unapproved_lists(list: list)
  end

  private

  attr_reader :list, :domain_config

  def show_musicbrainz_field?
    domain_config[:extra_show_fields].include?(:musicbrainz_series_id)
  end

  def research_prompt_supported?
    Admin::Lists::ResearchPromptModalComponent::DOMAIN_CONFIG.key?(list.type)
  end

  # An auto-generated list belongs to the generator: it rewrites the items
  # nightly, the model refuses hand edits, and deleting the list would take its
  # public URL, its RankedList row and its penalties with it. Hide every write
  # affordance rather than invite a click that will only be refused.
  def items_editable?
    helpers.current_user_can_write? && !list.auto_generated?
  end

  def metadata_card_visible?
    list.number_of_voters.present? ||
      list.estimated_quality.present? ||
      list.num_years_covered.present? ||
      (show_musicbrainz_field? && list.musicbrainz_series_id.present?)
  end
end
