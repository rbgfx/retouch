# frozen_string_literal: true

module Retouch
  module Operations
    WEIGHT_BITS = 20
    WEIGHT_SCALE = 1 << WEIGHT_BITS

    module_function

    def apply(image, name, *arguments, **options)
      raise TypeError, "image must be a Tessel::Image" unless image.is_a?(Tessel::Image)

      method = name.to_sym
      raise ArgumentError, "unknown operation: #{name}" unless respond_to?(method)

      public_send(method, image, *arguments, **options)
    end

    def info(image)
      colors = image.bytes.unpack("N*").uniq
      { width: image.width, height: image.height, format: image.metadata.fetch("format", "RGBA"), colors: colors.length,
        alpha: !Kernels::WeightedSum.opaque?(image), metadata: image.metadata.dup }
    end

    def resize(image, geometry, filter: :lanczos3, gravity: :center)
      geometry = Geometry.parse(geometry) unless geometry.is_a?(Geometry)
      width, height = geometry.target_size(image.width, image.height)
      output = resample(image, width, height, filter)
      if geometry.mode == :cover && geometry.width && geometry.height
        crop_width, crop_height = geometry.crop_size(image.width, image.height)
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
      output = Tessel::Color.pack(background) * (width * height)
      source_cx = (image.width - 1) / 2.0
      source_cy = (image.height - 1) / 2.0
      target_cx = (width - 1) / 2.0
      target_cy = (height - 1) / 2.0
      source = image.bytes
      height.times do |y|
        dy = y - target_cy
        width.times do |x|
          dx = x - target_cx
          sx = (cosine * dx) + (sine * dy) + source_cx
          sy = (-sine * dx) + (cosine * dy) + source_cy
          next unless sx.between?(0, image.width - 1) && sy.between?(0, image.height - 1)

          output[((y * width) + x) * 4, 4] = sample_bilinear(source, image.width, image.height, sx, sy).pack("C4")
        end
      end
      Tessel::Image.from_rgba(width, height, output, metadata: image.metadata)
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
      pixels = image.bytes.unpack("N*").map! { |pixel| matches[pixel] ? 0 : pixel }
      Tessel::Image.from_rgba(image.width, image.height, pixels.pack("N*"), metadata: image.metadata)
    end

    # Answers whether no channel of a packed pixel differs from the color by more than fuzz.
    def matching_pixels(color, fuzz)
      fuzz = Integer(fuzz)
      raise ArgumentError, "fuzz must be between 0 and 255" unless fuzz.between?(0, 255)

      target = Tessel::Color.pack(color).bytes
      Hash.new do |cache, pixel|
        cache[pixel] = [pixel].pack("N").bytes.zip(target).all? { |channel, reference| (channel - reference).abs <= fuzz }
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
      raise ArgumentError, "unknown resize filter: #{filter}" unless %i[nearest bilinear bicubic lanczos3].include?(filter)
      return image.scale_nearest(width, height) if filter == :nearest

      sums = Kernels::WeightedSum
      columns = sums.transpose(sums.rows(image))
      across = axis_weights(image.width, width, filter).map(&:transpose)
      down = axis_weights(image.height, height, filter).map(&:transpose)
      result = if sums.opaque?(image)
                 sums.opaque_rows(sums.transpose(sums.opaque_rows(columns, across, WEIGHT_BITS)), down, WEIGHT_BITS)
               else
                 divisor = 255 * WEIGHT_SCALE
                 premultiplied = sums.channel_sums(columns, across) { |column| premultiply(column) }.map! do |channels|
                   channels.map! { |sum| rounded_byte(sum, divisor) }.pack("C*")
                 end
                 sums.channel_sums(sums.transpose(premultiplied), down, &:bytes).map! { |channels| unpremultiply(channels) }
               end
      Tessel::Image.from_rgba(width, height, result.join, metadata: image.metadata)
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

    def sample_bilinear(source, width, height, x, y)
      x0 = x.floor
      y0 = y.floor
      fx = x - x0
      fy = y - y0
      left = x0 * 4
      right = [x0 + 1, width - 1].min * 4
      top = y0 * width * 4
      bottom = [y0 + 1, height - 1].min * width * 4
      red = green = blue = alpha_sum = 0.0
      [top + left, (1 - fx) * (1 - fy), top + right, fx * (1 - fy), bottom + left, (1 - fx) * fy, bottom + right, fx * fy].each_slice(2) do |offset, weight|
        alpha = source.getbyte(offset + 3)
        coverage = alpha / 255.0
        red += source.getbyte(offset) * coverage * weight
        green += source.getbyte(offset + 1) * coverage * weight
        blue += source.getbyte(offset + 2) * coverage * weight
        alpha_sum += alpha * weight
      end
      alpha = alpha_sum.round.clamp(0, 255)
      return [0, 0, 0, 0] unless alpha.positive?

      [(red * 255 / alpha).round.clamp(0, 255), (green * 255 / alpha).round.clamp(0, 255), (blue * 255 / alpha).round.clamp(0, 255), alpha]
    end

    private_class_method :matching_pixels, :resample, :premultiply, :unpremultiply, :rounded_byte, :axis_weights, :cubic, :lanczos, :copy_metadata, :pixel_rows, :from_pixel_rows, :rotate_quarter, :sample_bilinear
  end
end
