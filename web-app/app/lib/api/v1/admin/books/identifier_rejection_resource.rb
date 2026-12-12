# frozen_string_literal: true

module Api
  module V1
    module Admin
      module Books
        # A book's permanent identifier rejection as an admin API client sees it.
        # Key order here IS the order in config/api/v1/admin_openapi.yaml.
        # Root-anchor every ::Books:: reference.
        class IdentifierRejectionResource
          def initialize(rejection)
            @rejection = rejection
          end

          def to_h
            {
              id: @rejection.id,
              book_id: @rejection.book_id,
              family: @rejection.family,
              value: @rejection.value,
              note: @rejection.note,
              rejected_by: {id: @rejection.rejected_by_id, email: @rejection.rejected_by.email},
              removed_rows: @rejection.removed_rows,
              created_at: @rejection.created_at
            }
          end
        end
      end
    end
  end
end
