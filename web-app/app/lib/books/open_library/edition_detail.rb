# frozen_string_literal: true

module Books
  module OpenLibrary
    # One edition as served by `GET /editions/{key}`: an Edition's members
    # plus what only the singular endpoint knows. `work_key` is nil for an
    # edition the service links to no work.
    EditionDetail = Data.define(*Edition.members, :work_key, :redirected_from, :source_version) do
      def self.from_response(envelope)
        record = envelope["data"]

        new(
          **Edition.from_record(record).to_h,
          work_key: record.dig("work", "key"),
          redirected_from: (record["redirected_from"] || []).map { |key| key["key"] },
          source_version: envelope["source_version"]&.deep_symbolize_keys
        )
      end
    end
  end
end
