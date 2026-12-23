# frozen_string_literal: true

module Retouch
  module Kernels
    # Sums weighted samples along one axis. Lines hold three channels per pixel for
    # opaque images and four premultiplied channels for the others.
    module WeightedSum
      module_function

      def opaque?(image)
        image.bytes.unpack("N*").all? { |pixel| pixel & 255 == 255 }
      end

      def opaque_rgba(channels)
        return "".b if channels.empty?

        channels.pack("C*").unpack("a3" * (channels.length / 3)).join("\xFF".b) << 255
      end

      # Each tap is an [indices, weights] pair for one output pixel.
      def across(line, channels, taps)
        taps.each_with_object([]) do |(indices, weights), sums|
          red = green = blue = alpha = 0
          tap = 0
          while tap < weights.length
            offset = indices[tap] * channels
            weight = weights[tap]
            red += line[offset] * weight
            green += line[offset + 1] * weight
            blue += line[offset + 2] * weight
            alpha += line[offset + 3] * weight if channels == 4
            tap += 1
          end
          sums << red << green << blue
          sums << alpha if channels == 4
        end
      end

      def down(lines, weights)
        size = lines.first.length
        sums = Array.new(size)
        index = 0
        while index < size
          sum = 0
          tap = 0
          while tap < weights.length
            sum += lines[tap][index] * weights[tap]
            tap += 1
          end
          sums[index] = sum
          index += 1
        end
        sums
      end
    end
  end
end
