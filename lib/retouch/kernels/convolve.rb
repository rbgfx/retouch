# frozen_string_literal: true

module Retouch
  module Kernels
    module Convolve
      ALPHA_BITS = 16
      COLOR_BITS = 40
      private_constant :ALPHA_BITS, :COLOR_BITS

      module_function

      def gaussian(image, sigma)
        weights, radius = gaussian_weights(sigma, COLOR_BITS)
        return image.dup if image.width.zero? || image.height.zero?

        blur = WeightedSum.opaque?(image) ? ->(rows, taps) { WeightedSum.opaque_rows(rows, taps, COLOR_BITS) } : method(:translucent_rows)
        across = blur.call(WeightedSum.transpose(WeightedSum.rows(image)), edge_taps(image.width, radius, weights))
        output = blur.call(WeightedSum.transpose(across), edge_taps(image.height, radius, weights))
        Tessel::Image.from_rgba(image.width, image.height, output.join, metadata: image.metadata)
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

      def edge_taps(length, radius, weights)
        Array.new(length) { |position| [Array.new(weights.length) { |index| (position + index - radius).clamp(0, length - 1) }, weights] }
      end
      private_class_method :edge_taps

      def translucent_rows(rows, taps)
        premultiply = ->(row) { row.unpack("C*").each_slice(4).flat_map { |red, green, blue, alpha| [red * alpha, green * alpha, blue * alpha, alpha] } }
        half = 1 << (COLOR_BITS - 1)
        WeightedSum.channel_sums(rows, taps, &premultiply).map! do |sums|
          sums.each_slice(4).flat_map do |red, green, blue, alpha|
            alpha_byte = (alpha + half) >> COLOR_BITS
            next [0, 0, 0, 0] if alpha_byte.zero?

            rounding = alpha / 2
            [(red + rounding) / alpha, (green + rounding) / alpha, (blue + rounding) / alpha, alpha_byte]
          end.pack("C*")
        end
      end
      private_class_method :translucent_rows
    end
  end
end
