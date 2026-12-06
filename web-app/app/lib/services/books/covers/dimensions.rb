# frozen_string_literal: true

module Services
  module Books
    module Covers
      # Width and height from the image header, without decoding the pixels.
      module Dimensions
        module_function

        def call(bytes)
          image = Vips::Image.new_from_buffer(bytes, "")
          [image.width, image.height]
        rescue Vips::Error
          nil
        end
      end
    end
  end
end
