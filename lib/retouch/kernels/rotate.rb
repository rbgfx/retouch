# frozen_string_literal: true

module Retouch
  module Kernels
    # Turns images with bilinear samples. Positions have 32 binary places, and weights 12.
    module Rotate
      ONE = 1 << 32
      # Red, green, and blue of an opaque pixel in one Integer, 20 bits apart, so one multiplication weights all three.
      HALVES = (1 << 51) | (1 << 31) | (1 << 11)
      private_constant :ONE, :HALVES

      module_function

      # The image needs a border of one background pixel, which gives the turned image smooth edges.
      def call(image, width, height, radians, background)
        cosine = (Math.cos(radians) * ONE).round
        sine = (Math.sin(radians) * ONE).round
        stride = image.width
        source = image.bytes.unpack("N*")
        channels = source.map { |pixel| ((pixel >> 24) << 40) | (((pixel >> 16) & 255) << 20) | ((pixel >> 8) & 255) }
        opaque = WeightedSum.opaque?(image)
        # Without its border, an image is often opaque although the background is transparent.
        inner_opaque = opaque || WeightedSum.opaque?(image.crop(1, 1, stride - 2, image.height - 2))
        output = Array.new(width * height, background)
        height.times do |y|
          left = (((stride - 1) * ONE) - ((width - 1) * cosine) + (((2 * y) - height + 1) * sine)) / 2
          top = (((image.height - 1) * ONE) + ((width - 1) * sine) + (((2 * y) - height + 1) * cosine)) / 2
          first, last = overlap(span(left, cosine, (stride - 1) * ONE, width), span(top, -sine, (image.height - 1) * ONE, width))
          next if first >= last

          fast_first = first
          fast_last = last
          unless opaque
            fast_first, fast_last = overlap(span(left - ONE, cosine, (stride - 3) * ONE, width), span(top - ONE, -sine, (image.height - 3) * ONE, width)) if inner_opaque
            fast_first = fast_last = last if !inner_opaque || fast_first >= fast_last
          end
          mix(source, stride, left, top, cosine, sine, output, y * width, first, fast_first)
          mix_opaque(channels, stride, left, top, cosine, sine, output, y * width, fast_first, fast_last)
          mix(source, stride, left, top, cosine, sine, output, y * width, fast_last, last)
        end
        output.pack("N*")
      end

      # The first column whose position start + column * step is from 0 to below the limit, and the column after the last.
      def span(start, step, limit, count)
        return start.between?(0, limit - 1) ? [0, count] : [0, 0] if step.zero?

        first, last = step.positive? ? [-(start / step), -((start - limit) / step)] : [((start - limit) / -step) + 1, (start / -step) + 1]
        [first.clamp(0, count), last.clamp(0, count)]
      end

      def overlap(one, other) = [[one[0], other[0]].max, [one[1], other[1]].min]

      def mix_opaque(channels, stride, left, top, cosine, sine, output, row, column, last)
        x = left + (column * cosine)
        y = top - (column * sine)
        while column < last
          offset = ((y >> 32) * stride) + (x >> 32)
          across = (x >> 20) & 4095
          down = (y >> 20) & 4095
          both = (across * down) >> 12
          sum = (channels[offset] * (4096 - across - down + both)) + (channels[offset + 1] * (across - both)) +
                (channels[offset + stride] * (down - both)) + (channels[offset + stride + 1] * both) + HALVES
          output[row + column] = ((sum >> 28) & 0xff000000) | ((sum >> 16) & 0xff0000) | ((sum >> 4) & 0xff00) | 255
          x += cosine
          y -= sine
          column += 1
        end
      end

      def mix(source, stride, left, top, cosine, sine, output, row, column, last)
        x = left + (column * cosine)
        y = top - (column * sine)
        while column < last
          offset = ((y >> 32) * stride) + (x >> 32)
          one = source[offset]
          two = source[offset + 1]
          three = source[offset + stride]
          four = source[offset + stride + 1]
          if one == two && one == three && one == four
            output[row + column] = one
          else
            across = (x >> 20) & 4095
            down = (y >> 20) & 4095
            both = (across * down) >> 12
            first = (one & 255) * (4096 - across - down + both)
            second = (two & 255) * (across - both)
            third = (three & 255) * (down - both)
            fourth = (four & 255) * both
            sum = first + second + third + fourth
            alpha = (sum + 2048) >> 12
            output[row + column] =
              if alpha.zero? then 0
              else
                half = sum / 2
                red = (((one >> 24) * first) + ((two >> 24) * second) + ((three >> 24) * third) + ((four >> 24) * fourth) + half) / sum
                green = ((((one >> 16) & 255) * first) + (((two >> 16) & 255) * second) + (((three >> 16) & 255) * third) + (((four >> 16) & 255) * fourth) + half) / sum
                blue = ((((one >> 8) & 255) * first) + (((two >> 8) & 255) * second) + (((three >> 8) & 255) * third) + (((four >> 8) & 255) * fourth) + half) / sum
                (red << 24) | (green << 16) | (blue << 8) | alpha
              end
          end
          x += cosine
          y -= sine
          column += 1
        end
      end
      private_class_method :span, :overlap, :mix_opaque, :mix
    end
  end
end
