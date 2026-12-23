# frozen_string_literal: true

module Retouch
  module Kernels
    module Convolve
      module_function

      def gaussian(image, sigma)
        sigma = Float(sigma)
        raise ArgumentError, "sigma must be positive and at most 100" unless sigma.finite? && sigma.positive? && sigma <= 100

        radius = (sigma * 3).ceil
        weights = (-radius..radius).map { |offset| Math.exp(-(offset * offset) / (2 * sigma * sigma)) }
        total = weights.sum
        weights.map! { |weight| weight / total }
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
