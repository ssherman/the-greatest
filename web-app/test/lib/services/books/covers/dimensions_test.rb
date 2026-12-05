require "test_helper"

module Services
  module Books
    module Covers
      class DimensionsTest < ActiveSupport::TestCase
        test "reads a gif header" do
          assert_equal [60, 40], Dimensions.call(Vips::Image.black(60, 40).write_to_buffer(".gif"))
        end

        test "reads a jpeg header" do
          assert_equal [300, 450], Dimensions.call(Vips::Image.black(300, 450).write_to_buffer(".jpg"))
        end

        test "is nil for bytes that are not an image" do
          assert_nil Dimensions.call("<html>not an image</html>")
        end
      end
    end
  end
end
