# frozen_string_literal: true

module Retouch
  module Kernels
    module Convolve
      ALPHA_BITS = 16
      private_constant :ALPHA_BITS

      module_function

      def gaussian(image, sigma)
        weights, radius = gaussian_weights(sigma)
        channels = WeightedSum.opaque?(image) ? 3 : 4
        # Every pixel of an opaque image sums the same alpha, so one sum serves them all.
        alpha = weights.reduce(0.0) { |sum, weight| sum + (255 * weight) }
        across = edge_taps(image.width, radius).map { |indices| [indices, weights] }
        lines = Array.new(image.height) do |y|
          line = image.bytes.byteslice(y * image.width * 4, image.width * 4)
          normalize(WeightedSum.across(premultiply(line, channels), channels, across), channels, alpha)
        end
        lines.map! { |line| premultiply(line, channels) }
        output = edge_taps(image.height, radius).map do |indices|
          normalize(WeightedSum.down(lines.values_at(*indices), weights), channels, alpha)
        end
        Tessel::Image.from_rgba(image.width, image.height, output.join, metadata: image.metadata)
      end

      # Blurs the alpha channel into rows that reach `radius` pixels beyond each edge.
      # Only places where the alpha changes add to the sums, which are few in most images.
      def spread_alpha(image, sigma)
        weights, radius = gaussian_weights(sigma)
        weights.map! { |weight| (weight * (1 << ALPHA_BITS)).round }
        weights[radius] += (1 << ALPHA_BITS) - weights.sum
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

      def gaussian_weights(sigma)
        sigma = Float(sigma)
        raise ArgumentError, "sigma must be positive and at most 100" unless sigma.finite? && sigma.positive? && sigma <= 100

        radius = (sigma * 3).ceil
        weights = (-radius..radius).map { |offset| Math.exp(-(offset * offset) / (2 * sigma * sigma)) }
        total = weights.sum
        [weights.map! { |weight| weight / total }, radius]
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

      def edge_taps(length, radius)
        Array.new(length) { |position| Array.new((2 * radius) + 1) { |index| (position + index - radius).clamp(0, length - 1) } }
      end
      private_class_method :edge_taps

      def premultiply(line, channels)
        return line.unpack("a3x" * (line.bytesize / 4)).join.bytes if channels == 3

        line.unpack("C*").each_slice(4).flat_map do |red, green, blue, alpha|
          coverage = alpha / 255.0
          [red * coverage, green * coverage, blue * coverage, alpha]
        end
      end
      private_class_method :premultiply

      def normalize(sums, channels, opaque_alpha)
        if channels == 3
          sums.map! { |sum| (sum * 255 / opaque_alpha).round }
          return WeightedSum.opaque_rgba(sums)
        end

        sums.each_slice(4).flat_map do |red, green, blue, alpha|
          alpha_byte = alpha.round.clamp(0, 255)
          next [0, 0, 0, 0] unless alpha_byte.positive?

          [(red * 255 / alpha).round.clamp(0, 255), (green * 255 / alpha).round.clamp(0, 255), (blue * 255 / alpha).round.clamp(0, 255), alpha_byte]
        end.pack("C*")
      end
      private_class_method :normalize
    end
  end
end
