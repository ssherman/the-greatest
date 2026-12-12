# frozen_string_literal: true

require "test_helper"

class Books::LegacyBookshopImportJobTest < ActiveSupport::TestCase
  Result = Services::Books::BuyLinks::LegacyBookshopImport::Result

  test "applies the import and logs the counts" do
    counts = {imported: 2, skipped_missing_book: 1, skipped_bad_url: 0, unchanged: 3}
    Services::Books::BuyLinks::LegacyBookshopImport.expects(:call).with(dry_run: false)
      .returns(Result.new(success?: true, data: counts, errors: []))
    Rails.logger.expects(:info).with(regexp_matches(/imported.*2/))

    Books::LegacyBookshopImportJob.new.perform
  end

  test "logs errors when the import fails and does not raise" do
    Services::Books::BuyLinks::LegacyBookshopImport.expects(:call).with(dry_run: false)
      .returns(Result.new(success?: false, data: nil, errors: ["boom"]))
    Rails.logger.expects(:error).with(regexp_matches(/boom/))

    Books::LegacyBookshopImportJob.new.perform
  end
end
