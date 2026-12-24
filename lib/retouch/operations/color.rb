# frozen_string_literal: true

module Retouch
  module Operations
    module_function

    %i[grayscale invert brightness contrast gamma saturate opacity].each do |operation|
      define_method(operation) do |image, value = nil|
        Kernels::LUT.apply(image, operation, value)
      end
    end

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

    def tint(image, color, amount: 1.0)
      Kernels::LUT.apply(image, :tint, color, amount: Float(amount))
    end

    def quantize(image, colors: 256, dither: :none, palette: nil)
      Kernels.quantize(image, colors:, dither:, palette:)
    end
  end
end
