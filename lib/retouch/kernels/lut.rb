# frozen_string_literal: true

module Retouch
  module Kernels
    module LUT
      # The colors of sepia() in CSS: the share of red, green, and blue in each channel.
      SEPIA = [[0.393, 0.769, 0.189], [0.349, 0.686, 0.168], [0.272, 0.534, 0.131]].each(&:freeze).freeze
      # What eyes without one kind of cone see, for light in proportion to its energy, by Machado, Oliveira, and Fernandes (2009).
      COLORBLIND = {
        protanopia: [0.152286, 1.052583, -0.204868, 0.114503, 0.786281, 0.099216, -0.003882, -0.048116, 1.051998],
        deuteranopia: [0.367322, 0.860646, -0.227968, 0.280085, 0.672501, 0.047413, -0.011820, 0.042940, 0.968881],
        tritanopia: [1.255528, -0.076749, -0.178779, -0.078411, 0.930809, 0.147602, 0.004733, 0.691367, 0.303900]
      }.each_value(&:freeze).freeze
      LIGHT = 16_384
      private_constant :SEPIA, :COLORBLIND, :LIGHT

      module_function

      def apply(image, operation, value = nil, amount: 1.0)
        number = value.nil? || operation.to_sym == :tint ? nil : Float(value)
        raise ArgumentError, "value must be finite" if number && !number.finite?

        case operation.to_sym
        when :grayscale
          map_pixels(image) do |red, green, blue|
            gray = ((red * 2126) + (green * 7152) + (blue * 722) + 5000) / 10_000
            (gray << 16) | (gray << 8) | gray
          end
        when :invert
          map_channels(image, Array.new(256) { |channel| 255 - channel })
        when :brightness
          raise ArgumentError, "brightness must be between -255 and 255" unless number&.between?(-255, 255)

          map_channels(image, Array.new(256) { |channel| (channel + number).round.clamp(0, 255) })
        when :contrast
          raise ArgumentError, "contrast must be between 0 and 10" unless number&.between?(0, 10)

          map_channels(image, Array.new(256) { |channel| (((channel - 127.5) * number) + 127.5).round.clamp(0, 255) })
        when :gamma
          stretch(image, 0, 255, number)
        when :saturate
          raise ArgumentError, "saturation must be between 0 and 10" unless number&.between?(0, 10)

          map_pixels(image) do |red, green, blue|
            gray = (red * 0.2126) + (green * 0.7152) + (blue * 0.0722)
            ((gray + ((red - gray) * number)).round.clamp(0, 255) << 16) |
              ((gray + ((green - gray) * number)).round.clamp(0, 255) << 8) |
              (gray + ((blue - gray) * number)).round.clamp(0, 255)
          end
        when :hue
          raise ArgumentError, "hue needs an angle in degrees" unless number

          map_pixels(image) { |red, green, blue| turn_hue(red, green, blue, number / 60) }
        when :tint
          raise ArgumentError, "tint amount must be between 0 and 1" unless amount.is_a?(Numeric) && amount.finite? && amount.between?(0, 1)

          luts = Tessel::Color.pack(value).bytes.first(3).map do |tint|
            Array.new(256) { |channel| ((channel * (1 - amount)) + (tint * amount)).round }
          end
          map_channels(image, *luts)
        when :sepia
          raise ArgumentError, "sepia amount must be between 0 and 1" unless amount.finite? && amount.between?(0, 1)

          a, b, c, d, e, f, g, h, i = SEPIA.each_with_index.flat_map { |row, index| row.each_with_index.map { |weight, channel| (weight * amount) + (index == channel ? 1 - amount : 0) } }
          map_pixels(image) do |red, green, blue|
            (((red * a) + (green * b) + (blue * c)).round.clamp(0, 255) << 16) |
              (((red * d) + (green * e) + (blue * f)).round.clamp(0, 255) << 8) |
              ((red * g) + (green * h) + (blue * i)).round.clamp(0, 255)
          end
        when :opacity
          raise ArgumentError, "opacity must be between 0 and 1" unless number&.between?(0, 1)

          lut = Array.new(256) { |alpha| (alpha * number).round }
          rebuild(image, image.bytes.unpack("N*").map! { |pixel| (pixel & 0xffffff00) | lut[pixel & 255] })
        else
          raise ArgumentError, "unknown LUT operation: #{operation}"
        end
      end

      def colorblind(image, type)
        a, b, c, d, e, f, g, h, i = COLORBLIND.fetch(type.to_sym) { raise ArgumentError, "unknown kind of color blindness: #{type}; use #{COLORBLIND.keys.join(", ")}" }
        light = Array.new(256) { |value| LIGHT * (value <= 10 ? value / 3294.6 : (((value / 255.0) + 0.055) / 1.055)**2.4) }
        channel = Array.new(LIGHT + 1) do |value|
          share = value.fdiv(LIGHT)
          (255 * (share <= 0.0031308 ? 12.92 * share : (1.055 * (share**(1 / 2.4))) - 0.055)).round
        end
        map_pixels(image) do |red, green, blue|
          red = light[red]
          green = light[green]
          blue = light[blue]
          (channel[((red * a) + (green * b) + (blue * c)).round.clamp(0, LIGHT)] << 16) |
            (channel[((red * d) + (green * e) + (blue * f)).round.clamp(0, LIGHT)] << 8) |
            channel[((red * g) + (green * h) + (blue * i)).round.clamp(0, LIGHT)]
        end
      end

      # Moves the levels from black to white to the full range of each channel.
      def stretch(image, black, white, gamma)
        raise ArgumentError, "gamma must be positive and at most 10" unless gamma&.positive? && gamma <= 10

        map_channels(image, Array.new(256) { |channel| (255 * (((channel - black) / (white - black).to_f).clamp(0.0, 1.0)**(1.0 / gamma))).round })
      end

      # Moves a color along the color circle, which has six sectors from red over green and blue back to red.
      # The largest and the smallest channel keep their values, and with them the lightness.
      def turn_hue(red, green, blue, turn)
        low, high = [red, green, blue].minmax
        range = high - low
        return (red << 16) | (green << 8) | blue if range.zero?

        sector = if high == red then (green - blue).fdiv(range)
                 elsif high == green then (blue - red).fdiv(range) + 2
                 else (red - green).fdiv(range) + 4
                 end
        sector = (sector + turn) % 6
        middle = (low + (range * (1 - ((sector % 2) - 1).abs))).round
        case sector.floor
        when 0 then (high << 16) | (middle << 8) | low
        when 1 then (middle << 16) | (high << 8) | low
        when 2 then (low << 16) | (high << 8) | middle
        when 3 then (low << 16) | (middle << 8) | high
        when 4 then (middle << 16) | (low << 8) | high
        else (high << 16) | (low << 8) | middle
        end
      end
      private_class_method :turn_hue

      def map_channels(image, red_lut, green_lut = red_lut, blue_lut = red_lut)
        return map_bytes(image, red_lut) if red_lut == green_lut && red_lut == blue_lut && WeightedSum.opaque?(image)

        map_pixels(image) { |red, green, blue| (red_lut[red] << 16) | (green_lut[green] << 8) | blue_lut[blue] }
      end
      private_class_method :map_channels

      # String#tr replaces all bytes of an opaque image at once, and with them the alpha of 255.
      def map_bytes(image, lut)
        bytes = image.bytes.tr("\0-\xFF".b, lut.pack("C*").gsub(/[\\^-]/n) { |special| "\\#{special}" })
        place = lut[255] == 255 ? bytes.bytesize : 3
        while place < bytes.bytesize
          bytes.setbyte(place, 255)
          place += 4
        end
        Tessel::Image.from_rgba(image.width, image.height, bytes, metadata: image.metadata)
      end
      private_class_method :map_bytes

      # The block returns the new color as 0xRRGGBB. Alpha stays as it is.
      def map_pixels(image)
        rebuild(image, image.bytes.unpack("N*").map! { |pixel| (yield(pixel >> 24, (pixel >> 16) & 255, (pixel >> 8) & 255) << 8) | (pixel & 255) })
      end
      private_class_method :map_pixels

      def rebuild(image, pixels)
        Tessel::Image.from_rgba(image.width, image.height, pixels.pack("N*"), metadata: image.metadata)
      end
      private_class_method :rebuild
    end
  end
end
