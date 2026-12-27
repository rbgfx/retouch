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
      smooth_pixels = smooth.unpack("N*")
      # The result of each pair of an original and a blurred channel of opaque pixels.
      sharpened_channels = Hash.new do |cache, pair|
        original = pair >> 8
        cache[pair] = (original + (amount * (original - (pair & 255)))).round.clamp(0, 255)
      end
      index = -1
      pixels = source.unpack("N*").map! do |pixel|
        blurred_pixel = smooth_pixels[index += 1]
        next pixel if pixel == blurred_pixel
        if pixel & blurred_pixel & 255 == 255
          next (sharpened_channels[((pixel >> 16) & 0xff00) | (blurred_pixel >> 24)] << 24) |
            (sharpened_channels[((pixel >> 8) & 0xff00) | ((blurred_pixel >> 16) & 255)] << 16) |
            (sharpened_channels[(pixel & 0xff00) | ((blurred_pixel >> 8) & 255)] << 8) | 255
        end

        offset = index * 4
        original_alpha = source.getbyte(offset + 3) / 255.0
        smooth_alpha = smooth.getbyte(offset + 3) / 255.0
        3.times.inject(pixel & 255) do |result, channel|
          original = source.getbyte(offset + channel) * original_alpha
          blurred_color = smooth.getbyte(offset + channel) * smooth_alpha
          sharpened = original + (amount * (original - blurred_color))
          color = original_alpha.positive? ? (sharpened / original_alpha).round.clamp(0, 255) : 0
          result | (color << (24 - (8 * channel)))
        end
      end
      Tessel::Image.from_rgba(image.width, image.height, pixels.pack("N*"), metadata: image.metadata)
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

    # Turns the heights of a surface, where white is high, into the directions that it faces, as red for right, green
    # for up, and blue for away from it. White stands `height` pixels
    # above black. With `tile`, the image goes on at its other side.
    def normalmap(image, height: 10, tile: false)
      height = Float(height)
      raise ArgumentError, "normal map height must be finite" unless height.finite?
      return image.dup if image.width.zero? || image.height.zero?

      width = image.width
      grays = grayscale(image).bytes.unpack("N*").map! { |pixel| pixel >> 24 }
      rows = grays.each_slice(width).map { |row| tile ? [row[-1], *row, row[0]] : [row[0], *row, row[-1]] }
      rows = tile ? [rows[-1], *rows, rows[0]] : [rows[0], *rows, rows[-1]]
      # The color of each pair of slopes to the right and down, which are 8 times as steep as the grays.
      scale = height / (8 * 255)
      colors = Hash.new do |cache, pair|
        down, right = pair.divmod(4096)
        x = (2048 - right) * scale
        y = down * scale
        length = Math.sqrt((x * x) + (y * y) + 1)
        red, green, blue = [x, y, 1].map { |value| (((value / length) + 1) * 127.5).round }
        cache[pair] = (red << 24) | (green << 16) | (blue << 8) | 255
      end
      pixels = rows.each_cons(3).flat_map do |above, row, below|
        Array.new(width) do |x|
          a = above[x]
          b = above[x + 1]
          c = above[x + 2]
          d = below[x]
          e = below[x + 1]
          f = below[x + 2]
          colors[((d + e + e + f - a - b - b - c) * 4096) + c + f - a - d + (2 * (row[x + 2] - row[x])) + 2048]
        end
      end
      Tessel::Image.from_rgba(width, image.height, pixels.pack("N*"), metadata: image.metadata)
    end

    # Darkens everything outside of the regions. The color covers the rest by the amount from 0 to 1.
    def spotlight(image, *regions, color: "#000000", amount: 0.6)
      raise ArgumentError, "spotlight needs at least one region" if regions.empty?

      regions.inject(tint(image, color, amount:)) do |output, region|
        left, top, width, height = region_box(image, region)
        output.blit(image, left, top, sx: left, sy: top, w: width, h: height, blend: :copy)
      end
    end

    def in_region(image, region)
      left, top, width, height = region_box(image, region)
      image.dup.blit(yield(image.crop(left, top, width, height)), left, top, blend: :copy)
    end
    private_class_method :in_region

    # The part of the region that lies inside of the image.
    def region_box(image, region)
      geometry = region.is_a?(Geometry) ? region : Geometry.parse(region)
      width, height = geometry.crop_size(image.width, image.height)
      left, right = [geometry.offset_x, geometry.offset_x + width].map { |x| x.clamp(0, image.width) }
      top, bottom = [geometry.offset_y, geometry.offset_y + height].map { |y| y.clamp(0, image.height) }
      [left, top, right - left, bottom - top]
    end
    private_class_method :region_box
  end
end
