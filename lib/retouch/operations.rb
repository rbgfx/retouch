# frozen_string_literal: true

module Retouch
  module Operations
    WEIGHT_BITS = 20
    WEIGHT_SCALE = 1 << WEIGHT_BITS

    module_function

    def apply(image, name, *arguments, **options)
      raise TypeError, "image must be a Tessel::Image" unless image.is_a?(Tessel::Image)

      method = name.to_sym
      raise ArgumentError, Pipeline.unknown_operation(name) unless respond_to?(method)

      public_send(method, image, *arguments, **options)
    end

    def info(image)
      colors = image.bytes.unpack("N*").uniq
      { width: image.width, height: image.height, format: image.metadata.fetch("format", "RGBA"), colors: colors.length,
        alpha: !Kernels::WeightedSum.opaque?(image), metadata: image.metadata.dup }
    end

    # Returns the main colors with their shares of the image, the largest first, without transparent pixels.
    # Groups of similar colors join until the number is left, and each shows its most common color, not a mixture.
    def palette(image, colors: 5)
      colors = Integer(colors)
      raise ArgumentError, "colors must be between 1 and 32" unless colors.between?(1, 32)

      groups = color_groups(image)
      total = groups.sum(&:first)
      while groups.length > colors
        first, second = groups.combination(2).min_by do |(count, mean), (other, near)|
          (count * other).fdiv(count + other) * mean.zip(near).sum { |from, to| (from - to)**2 }
        end
        count = first[0] + second[0]
        mean = first[1].zip(second[1]).map { |from, to| ((from * first[0]) + (to * second[0])) / count }
        groups = (groups - [first, second]) << [count, mean, [first[2], second[2]].max]
      end
      groups.sort_by { |count, _, (_, color)| [-count, color] }.map { |count, _, (_, color)| { color: "##{color.pack("C3").unpack1("H*")}", share: count.fdiv(total).round(4) } }
    end

    # Returns the number of pixels, the mean, and the most common color with its number, for up to 64 similar colors.
    # Some 40,000 pixels are enough for a photo.
    def color_groups(image)
      step = Math.sqrt(image.width * image.height / 40_000.0).ceil
      pixels = 0.step(image.height - 1, step).flat_map do |y|
        row = image.bytes.byteslice(y * image.width * 4, image.width * 4).unpack("N*")
        step == 1 ? row : 0.step(image.width - 1, step).map { |x| row[x] }
      end
      pixels = pixels.filter_map { |pixel| pixel | 255 if pixel.anybits?(255) }
      return [] if pixels.empty?

      indices, = Tessel::Quantize.quantize(Tessel::Image.from_rgba(pixels.length, 1, pixels.pack("N*")), colors: 64)
      pixels.zip(indices.bytes).group_by(&:last).map do |_, members|
        list = members.map { |pixel, _| [pixel >> 24, (pixel >> 16) & 255, (pixel >> 8) & 255] }
        mean = list.transpose.map { |channel| channel.sum.fdiv(list.length) }
        color, = list.tally.max_by { |entry, count| [count, -entry.zip(mean).sum { |value, middle| (value - middle)**2 }] }
        [list.length, mean, [list.length, color]]
      end
    end
    private_class_method :color_groups

    # The source is the size that the geometry counts from, when the image is already smaller than its file.
    # A block can resize the image in another way, for the size and filter that it gets.
    def resize(image, geometry, filter: :lanczos3, gravity: :center, source: nil)
      geometry = Geometry.parse(geometry) unless geometry.is_a?(Geometry)
      source ||= [image.width, image.height]
      width, height = geometry.target_size(*source)
      output = block_given? ? yield(width, height, filter) : resample(image, width, height, filter)
      if geometry.mode == :cover && geometry.width && geometry.height
        crop_width, crop_height = geometry.crop_size(*source)
        x, y = Gravity.offset(output.width, output.height, crop_width, crop_height, gravity)
        x = geometry.offset_x unless geometry.offset_x.zero?
        y = geometry.offset_y unless geometry.offset_y.zero?
        output = output.crop(x.clamp(0, [output.width - crop_width, 0].max), y.clamp(0, [output.height - crop_height, 0].max), crop_width, crop_height)
      end
      output
    end

    def thumbnail(image, geometry, **options)
      result = resize(image, geometry, **options)
      Tessel::Image.from_rgba(result.width, result.height, result.bytes)
    end

    def crop(image, geometry, gravity: :north_west)
      geometry = Geometry.parse(geometry) unless geometry.is_a?(Geometry)
      width, height = geometry.crop_size(image.width, image.height)
      x, y = if geometry.offset_x.zero? && geometry.offset_y.zero?
               Gravity.offset(image.width, image.height, width, height, gravity)
             else
               [geometry.offset_x, geometry.offset_y]
             end
      copy_metadata(image.crop(x, y, width, height), image)
    end

    def flip(image) = image.flip_vertical

    def flop(image)
      from_pixel_rows(pixel_rows(image).map(&:reverse), image.width, image.height, image.metadata)
    end

    def rotate(image, degrees, background: [0, 0, 0, 0])
      angle = Float(degrees) % 360
      raise ArgumentError, "degrees must be finite" unless angle.finite?

      return image.dup if angle.zero?
      return rotate_quarter(image, 1) if angle == 90
      return rotate_quarter(image, 2) if angle == 180
      return rotate_quarter(image, 3) if angle == 270

      radians = angle * Math::PI / 180
      cosine = Math.cos(radians)
      sine = Math.sin(radians)
      width = ((image.width * cosine.abs) + (image.height * sine.abs)).ceil
      height = ((image.width * sine.abs) + (image.height * cosine.abs)).ceil
      bordered = Tessel::Image.new(image.width + 2, image.height + 2, fill: background)
      bordered.blit(image, 1, 1, blend: :copy)
      output = Kernels::Rotate.call(bordered, width, height, radians, Tessel::Color.pack(background).unpack1("N"))
      Tessel::Image.from_rgba(width, height, output, metadata: image.metadata)
    end

    # Turns an area with four corners, such as a sheet of paper on a photo, into a rectangle.
    # The corners go clockwise from the top left one: x1, y1, x2, y2, x3, y3, x4, y4.
    def perspective(image, *corners, size: nil)
      raise ArgumentError, "perspective needs x and y of four corners, clockwise from the top left one" unless corners.length == 8

      corners = corners.map { |value| Float(value) }.each_slice(2).to_a
      inside = corners.all? { |x, y| x.between?(0, image.width) && y.between?(0, image.height) }
      raise ArgumentError, "the corners must be inside of the image, which has #{image.width}x#{image.height} pixels" unless inside

      turns = corners.each_index.map do |index|
        (x0, y0), (x1, y1), (x2, y2) = corners.rotate(index)
        ((x1 - x0) * (y2 - y1)) - ((y1 - y0) * (x2 - x1))
      end
      raise ArgumentError, "the corners must go clockwise from the top left one, around an area without dents" unless turns.all?(&:positive?)
      raise ArgumentError, "size must be WIDTHxHEIGHT, such as 1240x1754" unless size.nil? || String(size).match?(/\A[1-9]\d*x[1-9]\d*\z/)

      top, right, bottom, left = corners.zip(corners.rotate).map { |(x0, y0), (x1, y1)| Math.hypot(x1 - x0, y1 - y0) }
      width = [top, bottom].max.round.clamp(1..)
      height = [left, right].max.round.clamp(1..)
      bordered = Tessel::Image.new(image.width + 2, image.height + 2)
      [0, 2, 1].product([0, 2, 1]) { |x, y| bordered.blit(image, x, y, blend: :copy) }
      result = Tessel::Image.from_rgba(width, height, Kernels::Perspective.call(bordered, width, height, corners), metadata: image.metadata)
      size ? resize(result, "#{size}!") : result
    end

    def pad(image, amount, color: [0, 0, 0, 0])
      amount = Integer(amount)
      raise ArgumentError, "padding must not be negative" if amount.negative?

      extend(image, image.width + (2 * amount), image.height + (2 * amount), color:, gravity: :center)
    end

    def extend(image, width, height, color: [0, 0, 0, 0], gravity: :center)
      width = Integer(width)
      height = Integer(height)
      raise ArgumentError, "canvas dimensions must be positive" unless width.positive? && height.positive?
      raise ArgumentError, "canvas cannot be smaller than image" if width < image.width || height < image.height

      x, y = Gravity.offset(width, height, image.width, image.height, gravity)
      Tessel::Image.new(width, height, fill: color, metadata: image.metadata).tap { |canvas| canvas.blit(image, x, y) }
    end

    def border(image, width, color = "#000000")
      width = Integer(width)
      raise ArgumentError, "border width must be positive" unless width.positive?

      pad(image, width, color:)
    end

    def trim(image, color: nil, fuzz: 0)
      background = matching_pixels(color || image[0, 0] || [0, 0, 0, 0], fuzz)
      left = image.width
      right = -1
      rows = pixel_rows(image).each_with_index.filter_map do |row, y|
        first = row.index { |pixel| !background[pixel] }
        next unless first

        left = [left, first].min
        right = [right, row.rindex { |pixel| !background[pixel] }].max
        y
      end
      return image.dup if rows.empty?

      copy_metadata(image.crop(left, rows.first, right - left + 1, rows.last - rows.first + 1), image)
    end

    def transparent(image, color, fuzz: 0)
      matches = matching_pixels(color, fuzz)
      # Packed pixels sort by their red, which rules out most pixels of a photo without a look at the other channels.
      red = Tessel::Color.pack(color).getbyte(0)
      lowest = (red - Integer(fuzz)) << 24
      highest = ((red + Integer(fuzz)) << 24) | 0xffffff
      pixels = image.bytes.unpack("N*").map! { |pixel| pixel < lowest || pixel > highest || !matches[pixel] ? pixel : 0 }
      Tessel::Image.from_rgba(image.width, image.height, pixels.pack("N*"), metadata: image.metadata)
    end

    # Answers whether no channel of a packed pixel differs from the color by more than fuzz.
    def matching_pixels(color, fuzz)
      fuzz = Integer(fuzz)
      raise ArgumentError, "fuzz must be between 0 and 255" unless fuzz.between?(0, 255)

      red, green, blue, alpha = Tessel::Color.pack(color).bytes
      Hash.new do |cache, pixel|
        cache[pixel] = ((pixel >> 24) - red).abs <= fuzz && (((pixel >> 16) & 255) - green).abs <= fuzz &&
                       (((pixel >> 8) & 255) - blue).abs <= fuzz && ((pixel & 255) - alpha).abs <= fuzz
      end
    end

    def pixel_rows(image)
      pixels = image.bytes.unpack("N*")
      Array.new(image.height) { |y| pixels[y * image.width, image.width] }
    end

    def from_pixel_rows(rows, width, height, metadata)
      Tessel::Image.from_rgba(width, height, rows.map { |row| row.pack("N*") }.join, metadata:)
    end

    def resample(image, width, height, filter)
      filter = filter.to_sym
      raise ArgumentError, "unknown resize filter: #{filter}; use nearest, bilinear, bicubic, or lanczos3" unless %i[nearest bilinear bicubic lanczos3].include?(filter)
      return image.scale_nearest(width, height) if filter == :nearest

      sums = Kernels::WeightedSum
      across = axis_weights(image.width, width, filter).map(&:transpose)
      down = axis_weights(image.height, height, filter).map(&:transpose)
      result = if sums.opaque?(image)
                 resample_opaque(image, across, down)
               else
                 divisor = 255 * WEIGHT_SCALE
                 premultiplied = sums.channel_sums(sums.transpose(sums.rows(image)), across) { |column| premultiply(column) }.map! do |channels|
                   channels.map! { |sum| rounded_byte(sum, divisor) }.pack("C*")
                 end
                 sums.channel_sums(sums.transpose(premultiplied), down, &:bytes).map! { |channels| unpremultiply(channels) }
               end
      Tessel::Image.from_rgba(width, height, result.join, metadata: image.metadata)
    end

    def resample_opaque(image, across, down)
      sums = Kernels::WeightedSum
      columns = sums.opaque_rows(sums.transpose(sums.rows(image)), across, WEIGHT_BITS)
      sums.opaque_rows(sums.transpose(columns), down, WEIGHT_BITS)
    end

    def premultiply(line)
      line.unpack("C*").each_slice(4).flat_map { |red, green, blue, alpha| [red * alpha, green * alpha, blue * alpha, alpha * 255] }
    end

    def unpremultiply(sums)
      sums.each_slice(4).flat_map do |red, green, blue, alpha_sum|
        alpha = rounded_byte(alpha_sum, WEIGHT_SCALE)
        next [0, 0, 0, 0] if alpha.zero?

        divisor = WEIGHT_SCALE * alpha
        [rounded_byte(red * 255, divisor), rounded_byte(green * 255, divisor), rounded_byte(blue * 255, divisor), alpha]
      end.pack("C*")
    end

    def rounded_byte(sum, divisor)
      return 0 if sum.negative?

      [(sum + (divisor / 2)) / divisor, 255].min
    end

    def axis_weights(source, target, filter)
      radius = { bilinear: 1, bicubic: 2, lanczos3: 3 }.fetch(filter)
      scale = [source.to_f / target, 1.0].max
      (0...target).map do |out|
        center = ((out + 0.5) * source / target) - 0.5
        first = (center - (radius * scale)).floor
        last = (center + (radius * scale)).ceil
        weights = Hash.new(0.0)
        (first..last).each do |index|
          distance = (center - index) / scale
          weight = case filter
                   when :bilinear then [1 - distance.abs, 0].max
                   when :bicubic then cubic(distance)
                   when :lanczos3 then lanczos(distance)
                   end
          weights[index.clamp(0, source - 1)] += weight
        end
        total = weights.values.sum
        fixed = weights.map { |index, weight| [index, ((weight / total) * WEIGHT_SCALE).round] }
        largest = fixed.each_index.max_by { |i| fixed[i][1].abs }
        fixed[largest][1] += WEIGHT_SCALE - fixed.sum { |_, weight| weight }
        fixed
      end
    end

    def cubic(value)
      value = value.abs
      return (((1.5 * value) - 2.5) * value * value) + 1 if value < 1
      return (((((-0.5 * value) + 2.5) * value) - 4) * value) + 2 if value < 2

      0.0
    end

    def lanczos(value)
      value = value.abs
      return 1.0 if value.zero?
      return 0.0 if value >= 3

      Math.sin(Math::PI * value) * Math.sin(Math::PI * value / 3) * 3 / (Math::PI * Math::PI * value * value)
    end

    def copy_metadata(output, source)
      Tessel::Image.from_rgba(output.width, output.height, output.bytes, metadata: source.metadata)
    end

    def rotate_quarter(image, turns)
      width, height = turns.odd? ? [image.height, image.width] : [image.width, image.height]
      rows = pixel_rows(image)
      rows = case turns
             when 1 then rows.transpose.map(&:reverse)
             when 2 then rows.reverse.map(&:reverse)
             else rows.transpose.reverse
             end
      from_pixel_rows(rows, width, height, image.metadata)
    end

    private_class_method :matching_pixels, :premultiply, :unpremultiply, :rounded_byte, :cubic, :lanczos, :copy_metadata, :pixel_rows, :from_pixel_rows, :rotate_quarter
  end
end
