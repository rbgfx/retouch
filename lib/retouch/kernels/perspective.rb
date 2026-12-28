# frozen_string_literal: true

module Retouch
  module Kernels
    # Draws an area with four corners as a rectangle, with bilinear samples.
    module Perspective
      HALVES = (1 << 51) | (1 << 31) | (1 << 11)
      private_constant :HALVES

      module_function

      # The image needs a border of one pixel. Corners go clockwise from the top left one, without this border.
      def call(image, width, height, corners)
        a, b, c, d, e, f, g, h = coefficients(corners)
        stride = image.width
        source = image.bytes.unpack("N*")
        opaque = WeightedSum.opaque?(image)
        channels = source.map { |pixel| ((pixel >> 24) << 40) | (((pixel >> 16) & 255) << 20) | ((pixel >> 8) & 255) } if opaque
        output = Array.new(width * height)
        index = 0
        height.times do |row|
          down = (row + 0.5) / height
          width.times do |column|
            across = (column + 0.5) / width
            # A pixel of the image has its middle at a half, and the border moves it by one.
            scale = 4096 / ((g * across) + (h * down) + 1)
            x = ((((a * across) + (b * down) + c) * scale) + 2048).to_i
            y = ((((d * across) + (e * down) + f) * scale) + 2048).to_i
            if opaque
              offset = ((y >> 12) * stride) + (x >> 12)
              x &= 4095
              y &= 4095
              both = (x * y) >> 12
              sum = (channels[offset] * (4096 - x - y + both)) + (channels[offset + 1] * (x - both)) +
                    (channels[offset + stride] * (y - both)) + (channels[offset + stride + 1] * both) + HALVES
              output[index] = ((sum >> 28) & 0xff000000) | ((sum >> 16) & 0xff0000) | ((sum >> 4) & 0xff00) | 255
            else
              Rotate.mix(source, stride, x << 20, y << 20, 0, 0, output, index, 0, 1)
            end
            index += 1
          end
        end
        output.pack("N*")
      end

      # The place of a point (u, v) of the rectangle, both from 0 to 1, is
      # ((a * u + b * v + c) / (g * u + h * v + 1), (d * u + e * v + f) / (g * u + h * v + 1)).
      def coefficients(corners)
        (x0, y0), (x1, y1), (x2, y2), (x3, y3) = corners
        right = [x1 - x2, y1 - y2]
        bottom = [x3 - x2, y3 - y2]
        rest = [x0 - x1 + x2 - x3, y0 - y1 + y2 - y3]
        area = ((right[0] * bottom[1]) - (bottom[0] * right[1])).to_f
        g = ((rest[0] * bottom[1]) - (bottom[0] * rest[1])) / area
        h = ((right[0] * rest[1]) - (rest[0] * right[1])) / area
        [x1 - x0 + (g * x1), x3 - x0 + (h * x3), x0, y1 - y0 + (g * y1), y3 - y0 + (h * y3), y0, g, h]
      end
      private_class_method :coefficients
    end
  end
end
