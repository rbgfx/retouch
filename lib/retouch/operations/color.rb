# frozen_string_literal: true

module Retouch
  module Operations
    module_function

    # A Ractor cannot call methods that define_method made.
    def grayscale(image, value = nil) = Kernels::LUT.apply(image, :grayscale, value)
    def invert(image, value = nil) = Kernels::LUT.apply(image, :invert, value)
    def brightness(image, value = nil) = Kernels::LUT.apply(image, :brightness, value)
    def contrast(image, value = nil) = Kernels::LUT.apply(image, :contrast, value)
    def gamma(image, value = nil) = Kernels::LUT.apply(image, :gamma, value)
    def saturate(image, value = nil) = Kernels::LUT.apply(image, :saturate, value)
    def hue(image, value = nil) = Kernels::LUT.apply(image, :hue, value)
    def opacity(image, value = nil) = Kernels::LUT.apply(image, :opacity, value)

    def levels(image, black, white, gamma: 1.0)
      black = Float(black)
      white = Float(white)
      raise ArgumentError, "levels must be between 0 and 255, with black below white" unless black >= 0 && white <= 255 && black < white

      Kernels::LUT.stretch(image, black, white, Float(gamma))
    end

    # The same levels apply to all three channels, so that gray stays gray.
    def normalize(image, clip: 0.001)
      clip = Float(clip)
      raise ArgumentError, "clip must be at least 0 and below 0.5" unless clip >= 0 && clip < 0.5

      counts = Array.new(256, 0)
      image.bytes.unpack("N*").tally.each do |pixel, count|
        [24, 16, 8].each { |shift| counts[(pixel >> shift) & 255] += count } if pixel.anybits?(255)
      end
      clipped = counts.sum * clip
      black, white = [counts, counts.reverse].map do |side|
        seen = 0
        side.index { |count| (seen += count) > clipped } || 0
      end
      black < 255 - white ? levels(image, black, 255 - white) : image.dup
    end

    # Without a level, uses the one that separates dark and light pixels best.
    def threshold(image, level = nil)
      gray = grayscale(image)
      level = level ? Float(level) : best_threshold(gray)
      raise ArgumentError, "threshold must be between 0 and 255" unless level.between?(0, 255)

      Kernels::LUT.stretch(gray, level.ceil - 1, level.ceil, 1.0)
    end

    # Otsu's method: the level with the largest variance between the pixels below it and the others.
    def best_threshold(gray)
      counts = Array.new(256, 0)
      gray.bytes.unpack("N*").tally.each { |pixel, count| counts[pixel >> 24] += count if pixel.anybits?(255) }
      total = counts.sum
      sum = counts.each_with_index.sum { |count, value| count * value }
      below = below_sum = 0
      scores = counts.each_with_index.map do |count, value|
        score = below.zero? || below == total ? 0 : (((sum * below) - (below_sum * total))**2).fdiv(below * (total - below))
        below += count
        below_sum += count * value
        score
      end
      best = scores.max
      return 128 unless best&.positive?

      # Every level inside a gap between the two groups is as good, so the middle one is used.
      levels = scores.each_index.select { |value| scores[value] == best }
      (levels.first + levels.last) / 2
    end
    private_class_method :best_threshold

    # Shows how people see the image who do not have one kind of cone in their eyes: the one for red, green, or blue.
    def colorblind(image, type = :deuteranopia) = Kernels::LUT.colorblind(image, type)

    def sepia(image, amount: 1.0)
      Kernels::LUT.apply(image, :sepia, amount: Float(amount))
    end

    def tint(image, color, amount: 1.0)
      Kernels::LUT.apply(image, :tint, color, amount: Float(amount))
    end

    def quantize(image, colors: 256, dither: :none, palette: nil)
      Kernels.quantize(image, colors:, dither:, palette:)
    end
  end
end
