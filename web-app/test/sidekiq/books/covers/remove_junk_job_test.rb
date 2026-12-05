require "test_helper"

class Books::Covers::RemoveJunkJobTest < ActiveSupport::TestCase
  test "runs RemoveJunk with apply the limit and the reason" do
    result = Services::Books::Covers::RemoveJunk::Result.new(success?: true, errors: [],
      data: {by_size: {"60x40" => 2}, by_month: {}, unknown_dimensions: 0, destroyed: 2})
    Services::Books::Covers::RemoveJunk.expects(:call).with(apply: true, limit: 7, only_reason: "too_small").returns(result)

    Books::Covers::RemoveJunkJob.new.perform(7, "too_small")
  end
end
