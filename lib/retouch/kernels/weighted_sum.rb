# frozen_string_literal: true

module Retouch
  module Kernels
    # Sums weighted rows of pixels. A row becomes one Integer with a 64-bit lane for each
    # channel, so one multiplication weights the whole row. Each tap is an [indices, weights]
    # pair for one output row, with increasing indices and integer weights.
    module WeightedSum
      LANE = 64
      LANE_MAX = (1 << LANE) - 1
      # Where the colors of two neighboring RGBA pixels end in their 64 bits.
      COLOR_SHIFTS = [8, 16, 24, 40, 48, 56].freeze
      OPAQUE_ALPHA = 0xff000000ff
      # Added to each lane, so that a negative sum does not borrow from the next lane.
      BIAS = 1 << 60
      private_constant :LANE, :LANE_MAX, :COLOR_SHIFTS, :OPAQUE_ALPHA, :BIAS

      module_function

      def opaque?(image)
        # The alpha of a little-endian pixel is its highest byte. The search ends in the first part with a lower one.
        0.step(image.bytes.bytesize - 1, 65_536).all? { |start| image.bytes.byteslice(start, 65_536).unpack("V*").min >= 0xff000000 }
      end

      def rows(image)
        image.bytes.unpack("a#{image.width * 4}" * image.height)
      end

      # Marshal stores an Integer as its bytes, from the lowest one, which is faster than hexadecimal digits.
      # The type "l" and the count of 16-bit parts before the bytes let it load nothing but an Integer.
      def to_integer(bytes)
        Marshal.load("\x04\bl+\x04".b << [bytes.bytesize / 2].pack("V") << bytes.reverse) # rubocop:disable Security/MarshalLoad
      end

      # Returns the lowest bytes, an even number of at least four. The added bit keeps leading zeros, and Marshal
      # stores smaller numbers in another way.
      def to_bytes(integer, size)
        Marshal.dump(integer | (1 << (size * 8))).byteslice(-size - 2, size).reverse
      end

      def transpose(rows)
        rows.map { |row| row.unpack("N*") }.transpose.map { |column| column.pack("N*") }
      end

      # Returns the output rows for opaque pixels. The weights of a tap add up to 1 << bits.
      def opaque_rows(rows, taps, bits)
        size = rows.first.bytesize
        plane = (size + 7) / 8 * LANE
        ones = ((1 << plane) - 1) / LANE_MAX
        all_ones = ((1 << (plane * COLOR_SHIFTS.length)) - 1) / LANE_MAX
        # A lane holds its rounded channel plus 256.
        start = all_ones * ((256 << bits) + (1 << (bits - 1)))
        split = lambda do |row|
          pixels = to_integer(row)
          COLOR_SHIFTS.each_with_index.sum { |shift, index| ((pixels >> shift) & (ones * 255)) << (plane * index) }
        end
        sums(rows, taps, start, split).map! do |sum|
          sum >>= bits
          positive = (sum >> 8) & all_ones
          too_large = (sum >> 9) & all_ones
          channels = (sum & (positive * 255)) | (too_large * 255)
          pixels = COLOR_SHIFTS.each_with_index.sum(ones * OPAQUE_ALPHA) { |shift, index| ((channels >> (plane * index)) & (ones * 255)) << shift }
          to_bytes(pixels, plane / 8).byteslice(-size, size)
        end
      end

      # Returns the weighted sums of each output row. The block turns a row into its channel values.
      def channel_sums(rows, taps, &block)
        start = join([BIAS] * rows.first.bytesize)
        sums(rows, taps, start, block >> method(:join)).map! do |sum|
          to_bytes(sum, rows.first.bytesize * LANE / 8).unpack("Q>*").map! { |value| value - BIAS }
        end
      end

      def sums(rows, taps, start, convert)
        lines = Hash.new { |cache, index| cache[index] = convert.call(rows[index]) }
        taps.map do |indices, weights|
          lines.delete_if { |index, _| index < indices.first }
          indices.zip(weights).sum(start) { |index, weight| lines[index] * weight }
        end
      end
      private_class_method :sums

      def join(values)
        to_integer(values.pack("Q>*"))
      end
      private_class_method :join
    end
  end
end
