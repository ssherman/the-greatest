require "test_helper"

module Services
  module Lists
    module Intake
      class RenewTest < ActiveSupport::TestCase
        setup do
          @admin = users(:admin_user)
          ::Books::List.unapproved.update_all(status: ::List.statuses[:approved])
          @list = ::Books::List.create!(name: "Waiting", status: :unapproved)
          @token = Queue.claim(user: @admin).data[:lease_token]
        end

        test "pushes the list and its audit out three hours" do
          travel 2.hours do
            result = Renew.call(list: @list, lease_token: @token)
            assert result.success?
            assert_in_delta 3.hours.from_now, @list.reload.lease_expires_at, 5.seconds
            assert_in_delta 3.hours.from_now, @list.list_audits.open.sole.lease_expires_at, 5.seconds
            assert_equal @list.lease_expires_at, result.data[:lease_expires_at]
          end
        end

        test "an expired lease is a conflict" do
          travel 3.hours + 1.minute do
            assert_equal :conflict, Renew.call(list: @list, lease_token: @token).errors.first[:code]
          end
        end

        test "a wrong token is a conflict" do
          assert_equal :conflict, Renew.call(list: @list, lease_token: "nope").errors.first[:code]
        end
      end
    end
  end
end
