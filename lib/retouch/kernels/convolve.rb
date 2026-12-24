# frozen_string_literal: true

module Retouch
  module Kernels
    module Convolve
      ALPHA_BITS = 16
      COLOR_BITS = 40
      # A weighted sum of 8-bit channels just fits into 32 bits.
      OPAQUE_BITS = 24
      private_constant :ALPHA_BITS, :COLOR_BITS, :OPAQUE_BITS

      module_function

      def gaussian(image, sigma)
        opaque, radius = gaussian_weights(sigma, OPAQUE_BITS)
        translucent, = gaussian_weights(sigma, COLOR_BITS)
        return image.dup if image.width.zero? || image.height.zero?

        across = blur_rows(WeightedSum.rows(image), opaque, translucent, radius)
        down = blur_rows(WeightedSum.transpose(across), opaque, translucent, radius)
        Tessel::Image.from_rgba(image.width, image.height, WeightedSum.transpose(down).join, metadata: image.metadata)
      end

      # Blurs the alpha channel into rows that reach `radius` pixels beyond each edge.
      # Only places where the alpha changes add to the sums, which are few in most images.
      def spread_alpha(image, sigma)
        weights, radius = gaussian_weights(sigma, ALPHA_BITS)
        bytes = image.bytes
        template = "x3C" * image.width
        blurred = Hash.new { |cache, alphas| cache[alphas] = spread_line(alphas, weights) }
        lines = Array.new(image.height) { |y| blurred[bytes.unpack(template, offset: y * image.width * 4)] }
        clear = Array.new(image.width + (2 * radius), 0)
        changes = [clear, *lines, clear].each_cons(2).map do |before, after|
          next [] if before.equal?(after)

          after.each_index.filter_map { |x| [x, after[x] - before[x]] if after[x] != before[x] }
        end
        sums = clear.dup
        half = 1 << ((2 * ALPHA_BITS) - 1)
        rows = Array.new(image.height + (2 * radius)) do |y|
          [y - (2 * radius), 0].max.upto([y, image.height].min) do |source_y|
            weight = weights[y - source_y]
            changes[source_y].each { |x, change| sums[x] += change * weight }
          end
          sums.map { |sum| (sum + half) >> (2 * ALPHA_BITS) }
        end
        [rows, radius]
      end

      # The weights are integers that add up to 1 << bits.
      def gaussian_weights(sigma, bits)
        sigma = Float(sigma)
        raise ArgumentError, "sigma must be positive and at most 100" unless sigma.finite? && sigma.positive? && sigma <= 100

        radius = (sigma * 3).ceil
        weights = (-radius..radius).map { |offset| Math.exp(-(offset * offset) / (2 * sigma * sigma)) }
        total = weights.sum
        weights.map! { |weight| (weight / total * (1 << bits)).round }
        weights[radius] += (1 << bits) - weights.sum
        [weights, radius]
      end
      private_class_method :gaussian_weights

      def spread_line(values, weights)
        changes = Array.new(values.length + weights.length - 1, 0)
        [0, *values, 0].each_cons(2).with_index do |(before, after), index|
          next if before == after

          weights.each_with_index { |weight, offset| changes[index + offset] += (after - before) * weight if index + offset < changes.length }
        end
        sum = 0
        changes.map! { |change| sum += change }
      end
      private_class_method :spread_line

      # Blurs each row along its length. The row and the weights become the digits of two integers,
      # so that the digits of their product are the weighted sums.
      def blur_rows(rows, opaque_weights, translucent_weights, radius)
        size = rows.first.bytesize
        ones = ((1 << (size * 8)) - 1) / 0xffffffff
        channel = ((1 << ((size + (8 * radius)) * 8)) - 1) / 0xffffffff * 255
        opaque_kernel = to_integer(opaque_weights.pack("N*"))
        translucent_kernel = to_integer(translucent_weights.flat_map { |weight| [0, 0, 0, weight] }.pack("Q>*"))
        blurred = Hash.new do |cache, row|
          padded = [row.byteslice(0, 4) * radius, row, row.byteslice(-4, 4) * radius].join
          pixels = to_integer(padded)
          cache[row] = if pixels & channel == channel
                         red, green, blue = [24, 16, 8].map do |shift|
                           sums = (((pixels >> shift) & channel) * opaque_kernel) >> (64 * radius)
                           (sums + (ones << (OPAQUE_BITS - 1))) & (ones * 0xff000000)
                         end
                         to_bytes(red | (green >> 8) | (blue >> 16) | (ones * 255), size)
                       else
                         sums = to_integer(premultiply(padded).pack("Q>*")) * translucent_kernel
                         unpremultiply(to_bytes(sums, (padded.bytesize + (8 * radius)) * 8).unpack("Q>#{size}", offset: 64 * radius))
                       end
        end
        rows.map { |row| blurred[row] }
      end
      private_class_method :blur_rows

      def to_integer(bytes)
        bytes.unpack1("H*").to_i(16)
      end
      private_class_method :to_integer

      def to_bytes(integer, size)
        [integer.to_s(16).rjust(size * 2, "0")].pack("H*")
      end
      private_class_method :to_bytes

      def premultiply(row)
        row.unpack("C*").each_slice(4).flat_map { |red, green, blue, alpha| [red * alpha, green * alpha, blue * alpha, alpha] }
      end
      private_class_method :premultiply

      def unpremultiply(sums)
        half = 1 << (COLOR_BITS - 1)
        sums.each_slice(4).flat_map do |red, green, blue, alpha|
          alpha_byte = (alpha + half) >> COLOR_BITS
          next [0, 0, 0, 0] if alpha_byte.zero?

          rounding = alpha / 2
          [(red + rounding) / alpha, (green + rounding) / alpha, (blue + rounding) / alpha, alpha_byte]
        end.pack("C*")
      end
      private_class_method :unpremultiply
    end
  end
end
