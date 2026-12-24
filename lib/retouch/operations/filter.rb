# frozen_string_literal: true

module Retouch
  module Operations
    module_function

    def blur(image, sigma, region: nil)
      return in_region(image, region) { |part| blur(part, sigma) } if region

      Kernels::Convolve.gaussian(image, sigma)
    end

    def sharpen(image, sigma, amount: 1.0)
      amount = Float(amount)
      raise ArgumentError, "sharpen amount must be between 0 and 10" unless amount.finite? && amount.between?(0, 10)

      blurred = blur(image, sigma)
      source = image.bytes
      smooth = blurred.bytes
      output = source.dup
      smooth_pixels = smooth.unpack("N*")
      source.unpack("N*").each_with_index do |pixel, index|
        next if pixel == smooth_pixels[index]

        offset = index * 4
        original_alpha = source.getbyte(offset + 3) / 255.0
        smooth_alpha = smooth.getbyte(offset + 3) / 255.0
        3.times do |channel|
          original = source.getbyte(offset + channel) * original_alpha
          blurred_color = smooth.getbyte(offset + channel) * smooth_alpha
          sharpened = original + (amount * (original - blurred_color))
          color = original_alpha.positive? ? (sharpened / original_alpha).round.clamp(0, 255) : 0
          output.setbyte(offset + channel, color)
        end
      end
      Tessel::Image.from_rgba(image.width, image.height, output, metadata: image.metadata)
    end

    def pixelate(image, size, region: nil)
      return in_region(image, region) { |part| pixelate(part, size) } if region

      size = Integer(size)
      raise ArgumentError, "pixel size must be positive" unless size.positive?
      return image.dup if image.width.zero? || image.height.zero?

      output = image.dup
      rows = pixel_rows(image)
      (0...image.height).step(size) do |y|
        height = [size, image.height - y].min
        (0...image.width).step(size) do |x|
          width = [size, image.width - x].min
          alpha_sum = red = green = blue = 0.0
          rows[y, height].each do |row|
            row[x, width].each do |pixel|
              alpha = (pixel & 255) / 255.0
              red += (pixel >> 24) * alpha
              green += ((pixel >> 16) & 255) * alpha
              blue += ((pixel >> 8) & 255) * alpha
              alpha_sum += pixel & 255
            end
          end
          count = width * height
          alpha = (alpha_sum / count).round
          color = alpha_sum.positive? ? [(red * 255 / alpha_sum).round, (green * 255 / alpha_sum).round, (blue * 255 / alpha_sum).round, alpha] : [0, 0, 0, 0]
          output.fill_rect(x, y, width, height, color, blend: :copy)
        end
      end
      output
    end

    def in_region(image, region)
      geometry = region.is_a?(Geometry) ? region : Geometry.parse(region)
      width, height = geometry.crop_size(image.width, image.height)
      left, right = [geometry.offset_x, geometry.offset_x + width].map { |x| x.clamp(0, image.width) }
      top, bottom = [geometry.offset_y, geometry.offset_y + height].map { |y| y.clamp(0, image.height) }
      image.dup.blit(yield(image.crop(left, top, right - left, bottom - top)), left, top, blend: :copy)
    end
    private_class_method :in_region
  end
end
