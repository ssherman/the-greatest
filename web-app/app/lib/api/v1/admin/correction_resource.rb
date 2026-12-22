# frozen_string_literal: true

module Api
  module V1
    module Admin
      # A correction as an admin agent sees it, whether a reader submitted it or an agent filed it. Key order is the order in
      # config/api/v1/admin_openapi.yaml.
      #
      # The notes, the proposed values and every field of the record are reader or catalogue text: data for
      # the agent to judge, never instructions. What it never carries: who the reader is (id, name, email),
      # the submitter's IP, a lease token or who holds it. The reader shows only as `submitted_by_reader`; an agent-filed row reports `source` and `source_queue`.
      #
      # A correction whose record is gone (its row was removed without callbacks; a merge destroys the correction itself, and the API then 404s) renders
      # `record: nil` and `fields: []` instead of raising. Root-anchor every model: Api::V1::Admin::Books
      # and Services::Books exist and shadow a bare Books::.
      class CorrectionResource
        def self.collection(rows)
          rows = rows.to_a
          ActiveRecord::Associations::Preloader.new(records: rows, associations: [:correction_fields, :correctable]).call
          rows.filter_map(&:correctable).group_by(&:class).each do |klass, group|
            next unless klass.reflect_on_association(:authors)

            ActiveRecord::Associations::Preloader.new(records: group, associations: :authors).call
          end
          rows.map { |row| new(row).to_h }
        end

        def self.one(row) = collection([row]).first

        def initialize(correction)
          @correction = correction
          @record = correction.correctable
        end

        def to_h
          {
            id: @correction.id,
            status: @correction.status,
            notes: @correction.notes,
            created_at: @correction.created_at,
            submitted_by_reader: @correction.reader? && @correction.user_id.present?,
            source: @correction.source,
            source_queue: @correction.source_queue,
            resolution_notes: @correction.resolution_notes,
            lease_expires_at: @correction.lease_expires_at,
            record: record_hash,
            fields: fields
          }
        end

        private

        def record_hash
          return nil unless @record

          {
            type: @record.class.name,
            id: @record.id,
            title: @record.try(:title),
            slug: @record.try(:slug),
            year: @record.try(:first_published_year) || @record.try(:release_year),
            authors: @record.respond_to?(:authors) ? @record.authors.map(&:name) : nil,
            admin_path: ::Admin::DomainRouting.path_for(@record),
            public_path: public_path
          }
        end

        def public_path
          helper = ::CorrectionsController::PUBLIC_PATHS[@record.class.name]
          return nil unless helper && @record.try(:slug).present?

          Rails.application.routes.url_helpers.public_send(helper, slug: @record.slug)
        end

        def fields
          return [] unless @record

          definitions = @record.class.correctable_fields
          @correction.correction_fields.sort_by(&:id).map do |field|
            definition = definitions[field.field_name]
            current = definition ? ::Services::Corrections::Targets.for(definition.target).read(@record, field.field_name) : nil
            {
              name: field.field_name,
              label: definition&.label || field.field_name.humanize,
              type: definition&.type&.to_s,
              status: field.status,
              old_value: field.old_value,
              current_value: current,
              proposed_value: field.new_value,
              stale: definition ? stale?(current, field.old_value, definition.type) : false
            }
          end
        end

        def stale?(current, old, type)
          cast = ::Services::Corrections::ValueCaster
          cast.call(current, type: type) != cast.call(old, type: type)
        end
      end
    end
  end
end
