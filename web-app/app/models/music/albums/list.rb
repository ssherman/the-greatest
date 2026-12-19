# == Schema Information
#
# Table name: lists
#
#  id                    :bigint           not null, primary key
#  activate_after_audit  :boolean          default(FALSE), not null
#  activated_at          :datetime
#  auto_generated_kind   :integer
#  auto_generated_year   :integer
#  category_specific     :boolean
#  claims                :integer          default(0), not null
#  covered_year          :integer
#  creator_specific      :boolean
#  description           :text
#  estimated_quality     :integer          default(0), not null
#  high_quality_source   :boolean
#  items_json            :jsonb
#  items_need_revision   :boolean          default(FALSE), not null
#  lease_expires_at      :datetime
#  lease_token           :string
#  location_specific     :boolean
#  name                  :string           not null
#  needs_human_at        :datetime
#  num_years_covered     :integer
#  number_of_voters      :integer
#  raw_content           :text
#  simplified_content    :text
#  source                :string
#  source_country_origin :string
#  status                :integer          default("unapproved"), not null
#  submitted_at          :datetime
#  submitter_email       :string
#  submitter_ip          :string
#  type                  :string           not null
#  url                   :string
#  voter_count_estimated :boolean
#  voter_count_unknown   :boolean
#  voter_details         :text
#  voter_names_unknown   :boolean
#  wizard_state          :jsonb
#  year_published        :integer
#  yearly_award          :boolean
#  created_at            :datetime         not null
#  updated_at            :datetime         not null
#  claimed_by_id         :bigint
#  musicbrainz_series_id :string
#  submitted_by_id       :bigint
#
# Indexes
#
#  index_lists_on_activated_at                           (activated_at)
#  index_lists_on_claimed_by_id                          (claimed_by_id)
#  index_lists_on_covered_year                           (covered_year)
#  index_lists_on_submitted_at                           (submitted_at)
#  index_lists_on_submitted_by_id                        (submitted_by_id)
#  index_lists_on_type_and_auto_generated_kind_and_year  (type,auto_generated_kind,auto_generated_year) UNIQUE NULLS NOT DISTINCT WHERE (auto_generated_kind IS NOT NULL)
#
# Foreign Keys
#
#  fk_rails_...  (claimed_by_id => users.id)
#  fk_rails_...  (submitted_by_id => users.id)
#
module Music
  module Albums
    class List < ::List
      has_many :list_items, -> { order(:position) }, foreign_key: :list_id, dependent: :destroy, inverse_of: :list

      # Scopes for eager loading list items with albums and all associations
      scope :with_albums_for_display, -> {
        includes(
          list_items: {
            listable: [
              :artists,
              :categories,
              {primary_image: {file_attachment: {blob: {variant_records: {image_attachment: :blob}}}}}
            ]
          }
        )
      }
    end
  end
end
