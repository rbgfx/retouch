# frozen_string_literal: true

module Retouch
  module Operations
    module_function

    BLENDS = %i[normal multiply screen overlay darken lighten add].freeze

    def overlay(image, source, x: nil, y: nil, gravity: :center, margin: 0, opacity: 1.0, mode: :normal)
      source = ImageIO.read(source) unless source.is_a?(Tessel::Image)
      opacity = Float(opacity)
      mode = mode.to_sym
      raise ArgumentError, "opacity must be between 0 and 1" unless opacity.finite? && opacity.between?(0, 1)
      raise ArgumentError, "unknown blend mode: #{mode}; use #{BLENDS.join(", ")}" unless BLENDS.include?(mode)

      margin = Integer(margin)
      offset_x, offset_y = Gravity.offset(image.width - (2 * margin), image.height - (2 * margin), source.width, source.height, gravity).map { |offset| offset + margin }
      offset_x = Integer(x) unless x.nil?
      offset_y = Integer(y) unless y.nil?
      first = [offset_x, 0].max
      last = [offset_x + source.width, image.width].min
      return image.dup if first >= last

      rows = pixel_rows(image)
      alphas = Array.new(256) { |alpha| (alpha * opacity).round }
      channels = channel_blends(mode)
      pixel_rows(source).each_with_index do |source_row, source_y|
        next unless (source_y + offset_y).between?(0, image.height - 1)

        row = rows[source_y + offset_y]
        (first...last).each do |x|
          source_pixel = source_row[x - offset_x]
          alpha = alphas[source_pixel & 255]
          row[x] = blend_pixel(row[x], (source_pixel & 0xffffff00) | alpha, channels) if alpha.positive?
        end
      end
      from_pixel_rows(rows, image.width, image.height, image.metadata)
    end

    def watermark(image, source, **options)
      overlay(image, source, **options)
    end

    def rect(image, x, y, width, height, color = "#ffffff", fill: false, line_width: 1)
      x = Integer(x)
      y = Integer(y)
      width = Integer(width)
      height = Integer(height)
      line_width = Integer(line_width)
      raise ArgumentError, "rectangle dimensions must be positive" unless width.positive? && height.positive?
      raise ArgumentError, "rectangle line width must be positive" unless line_width.positive?

      output = image.dup
      if fill || 2 * line_width >= [width, height].min
        output.fill_rect(x, y, width, height, color, blend: :alpha)
      else
        sides = height - (2 * line_width)
        output.fill_rect(x, y, width, line_width, color, blend: :alpha)
        output.fill_rect(x, y + height - line_width, width, line_width, color, blend: :alpha)
        output.fill_rect(x, y + line_width, line_width, sides, color, blend: :alpha)
        output.fill_rect(x + width - line_width, y + line_width, line_width, sides, color, blend: :alpha)
      end
      output
    end

    Mask = Struct.new(:width, :height, :bytes)
    ROW_PARTS = 8
    private_constant :Mask, :ROW_PARTS

    # The position and the size are those of the rectangle around the ellipse, as for rect.
    def ellipse(image, x, y, width, height, color = "#ffffff", fill: false, line_width: 1)
      x, y, width, height, line_width = [x, y, width, height, line_width].map { |value| Integer(value) }
      raise ArgumentError, "ellipse dimensions must be positive" unless width.positive? && height.positive?
      raise ArgumentError, "ellipse line width must be positive" unless line_width.positive?

      across = width / 2.0
      down = height / 2.0
      edges = [[across, down, 1]]
      edges << [across - line_width, down - line_width, -1] unless fill || 2 * line_width >= [width, height].min
      rows = Array.new(height) { |row| ellipse_row(row - down, across, edges, width) }
      image.dup.blit_mask(Mask.new(width, height, rows.join), x, y, color)
    end

    # How much of each pixel in a row is inside. Each thin part of the row starts and ends with a part of a pixel.
    def ellipse_row(top, middle, edges, width)
      steps = Array.new(width + 2, 0.0)
      edges.product(Array.new(ROW_PARTS) { |part| top + ((part + 0.5) / ROW_PARTS) }) do |(across, down, sign), distance|
        next if distance.abs >= down

        half = across * Math.sqrt(1 - ((distance / down)**2))
        [[middle - half, sign], [middle + half, -sign]].each do |place, change|
          column = place.floor
          steps[column] += change * (column + 1 - place)
          steps[column + 1] += change * (place - column)
        end
      end
      inside = 0.0
      steps.first(width).map! { |step| ((inside += step) * 255 / ROW_PARTS).round.clamp(0, 255) }.pack("C*")
    end
    private_class_method :ellipse_row

    def arrow(image, x1, y1, x2, y2, color = "#ffffff", width: 1, head: 8)
      x1, y1, x2, y2 = [x1, y1, x2, y2].map { |value| Integer(value) }
      width = Integer(width)
      head = Float(head)
      raise ArgumentError, "arrow width must be positive" unless width.positive?
      raise ArgumentError, "arrow head length must be non-negative and finite" unless head.finite? && head >= 0

      output = image.dup
      # Strokes overlap, so a translucent arrow is drawn apart and blended once.
      canvas = Tessel::Color.pack(color).getbyte(3) == 255 ? output : Tessel::Image.new(image.width, image.height)
      draw_line(canvas, x1, y1, x2, y2, color, width)
      distance = Math.hypot(x2 - x1, y2 - y1)
      if head.positive? && distance.positive?
        angle = Math.atan2(y2 - y1, x2 - x1)
        [angle + (0.65 * Math::PI), angle - (0.65 * Math::PI)].each do |side|
          draw_line(canvas, x2, y2, (x2 + (Math.cos(side) * head)).round, (y2 + (Math.sin(side) * head)).round, color, width)
        end
      end
      output.blit(canvas, 0, 0) unless canvas.equal?(output)
      output
    end

    def round(image, radius)
      radius = Integer(radius)
      raise ArgumentError, "corner radius must be positive" unless radius.positive?

      radius = [radius, image.width / 2.0, image.height / 2.0].min
      rows = pixel_rows(image)
      size = radius.ceil
      size.times do |y|
        size.times do |x|
          coverage = radius + 0.5 - Math.hypot(radius - x - 0.5, radius - y - 0.5)
          next if coverage >= 1

          [y, image.height - 1 - y].uniq.each do |row|
            [x, image.width - 1 - x].uniq.each do |column|
              pixel = rows[row][column]
              alpha = ((pixel & 255) * [coverage, 0].max).round
              rows[row][column] = alpha.zero? ? 0 : (pixel & 0xffffff00) | alpha
            end
          end
        end
      end
      from_pixel_rows(rows, image.width, image.height, image.metadata)
    end

    def shadow(image, sigma, color: "#00000080", x: 0, y: nil)
      red, green, blue, opacity = Tessel::Color.pack(color).bytes
      alphas, spread = Kernels::Convolve.spread_alpha(image, sigma)
      x = Integer(x)
      y = y.nil? ? (Float(sigma) / 2).round : Integer(y)
      pixels = Array.new(256) { |alpha| [red, green, blue, (alpha * opacity / 255.0).round].pack("C4") }
      width = image.width + (2 * spread)
      height = image.height + (2 * spread)
      layer = Tessel::Image.from_rgba(width, height, alphas.map { |row| row.map { |alpha| pixels[alpha] }.join }.join)
      left = [spread - x, 0].max
      top = [spread - y, 0].max
      output = Tessel::Image.new(left + image.width + [spread + x, 0].max, top + image.height + [spread + y, 0].max, metadata: image.metadata)
      output.blit(layer, left + x - spread, top + y - spread, blend: :copy)
      output.blit(image, left, top)
    end

    # Fills what is transparent. Two colors blend along the angle, which works as in CSS: 180 goes from top to bottom, 90 from left to right.
    def background(image, color, second = nil, angle: 180)
      canvas = Tessel::Image.new(image.width, image.height, fill: color, metadata: image.metadata)
      fill_gradient(canvas, color, second, Float(angle)) if second
      canvas.blit(image, 0, 0)
    end

    def fill_gradient(canvas, first, second, angle)
      raise ArgumentError, "the angle must be finite" unless angle.finite?

      first, second = [first, second].map { |color| Tessel::Color.pack(color).bytes }
      steps = 1023
      ramp = Array.new(steps + 1) { |step| first.zip(second).map { |from, to| (from + ((to - from) * step.fdiv(steps))).round }.pack("C4").unpack1("N") }
      right = Math.sin(angle * Math::PI / 180).round(12)
      down = -Math.cos(angle * Math::PI / 180).round(12)
      scale = steps / ((canvas.width * right.abs) + (canvas.height * down.abs))
      across = right * scale
      rows = Array.new(canvas.height) do |y|
        start = (steps / 2.0) + ((y + 0.5 - (canvas.height / 2.0)) * down * scale) + ((0.5 - (canvas.width / 2.0)) * across)
        across.zero? ? [ramp[start.round]] * canvas.width : Array.new(canvas.width) { |x| ramp[(start + (x * across)).round] }
      end
      canvas.blit(Tessel::Image.from_rgba(canvas.width, canvas.height, rows.flatten.pack("N*")), 0, 0, blend: :copy)
    end
    private_class_method :fill_gradient

    def text(image, string, x: 0, y: 0, at: nil, size: 16, font: nil, color: "#ffffff", background: nil, padding: 4, width: nil, align: nil, antialias: true)
      begin
        require "glyphic"
      rescue LoadError => e
        raise Error, "text requires the glyphic gem (gem install glyphic)", cause: e
      end
      size = Integer(size)
      raise ArgumentError, "font size must be positive" unless size.positive?

      font_object = font ? Glyphic.load(font, size:, antialias:) : Glyphic.default
      warn_of_missing_characters(font_object, String(string))
      scale = font ? 1.0 : size.to_f / font_object.line_height
      color = Tessel::Color.pack(color).bytes
      rendered = if width || align
                   text_box(font_object, String(string), width && (Integer(width) / scale), align || text_align(at), color)
                 else
                   font_object.render(String(string), color:)
                 end
      rendered = rendered.scale_nearest([(rendered.width * scale).round, 1].max, [(rendered.height * scale).round, 1].max) if scale != 1
      text_width = rendered.width
      text_height = rendered.height
      padding = Integer(padding)
      raise ArgumentError, "text padding must not be negative" if padding.negative?

      if at
        x, y = Gravity.offset(image.width, image.height, text_width + (padding * 2), text_height + (padding * 2), at)
        x += padding
        y += padding
      else
        x = Integer(x)
        y = Integer(y)
      end
      output = image.dup
      output.fill_rect(x - padding, y - padding, text_width + (padding * 2), text_height + (padding * 2), background, blend: :alpha) if background
      output.blit(rendered, x, y)
      output
    end

    def warn_of_missing_characters(font, string)
      return if string.ascii_only?

      missing = string.unicode_normalize.gsub(/[\p{C}\p{M}\s]/, "").each_char.uniq.reject { |character| font.glyph?(character) }
      warn "Retouch has no letter shapes for #{missing.first(10).join(" ")}; pass a font with these characters." if missing.any?
    end
    private_class_method :warn_of_missing_characters

    # Lines of text at the right edge end there, and lines in the middle are centered.
    def text_align(gravity)
      case gravity.to_s
      when /west\z/, "" then :left
      when /east\z/ then :right
      else :center
      end
    end
    private_class_method :text_align

    # A word that is wider than the width makes the box wider.
    def text_box(font, string, width, align, color)
      raise Error, "width and align of text require glyphic >= 0.2.0" if Gem::Version.new(Glyphic::VERSION) < Gem::Version.new("0.2.0")

      align = align.to_sym
      raise ArgumentError, "text align must be left, center, or right" unless %i[left center right].include?(align)
      raise ArgumentError, "text width must be positive" if width && !width.positive?

      width = [width&.floor, font.measure(string, width: width&.floor).first].compact.max
      height = font.measure(string, width:).last
      Tessel::Image.new(width, height).tap { |box| font.draw_text_box(box, x: 0, y: 0, width:, text: string, color:, align:) }
    end
    private_class_method :text_box

    # Pixels are 0xRRGGBBAA integers.
    def blend_pixel(destination, source, channels)
      return source if destination.nobits?(255)

      alphas = ((destination & 255) << 24) | ((source & 255) << 16)
      red = channels[alphas | ((destination >> 24) << 8) | (source >> 24)]
      green = channels[alphas | ((destination >> 8) & 0xff00) | ((source >> 16) & 255)]
      blue = channels[alphas | (destination & 0xff00) | ((source >> 8) & 255)]
      (red << 24) | (green << 16) | (blue << 8) | blend_alpha(destination & 255, source & 255)
    end
    private_class_method :blend_pixel

    def blend_alpha(destination, source)
      return 255 if destination == 255

      source_alpha = source / 255.0
      ((source_alpha + ((destination / 255.0) * (1 - source_alpha))) * 255).round.clamp(0, 255)
    end
    private_class_method :blend_alpha

    # Maps 0xDDSSddss (both alphas, then both channel values) to the blended channel.
    def channel_blends(mode)
      Hash.new do |cache, key|
        cache.clear if cache.size >= 1 << 18
        destination_alpha, source_alpha, destination_color, source_color = [24, 16, 8, 0].map { |shift| ((key >> shift) & 255) / 255.0 }
        output_alpha = source_alpha + (destination_alpha * (1 - source_alpha))
        blended = blend_channel(destination_color, source_color, mode)
        premultiplied = ((1 - source_alpha) * destination_alpha * destination_color) + ((1 - destination_alpha) * source_alpha * source_color) + (source_alpha * destination_alpha * blended)
        cache[key] = (premultiplied / output_alpha * 255).round.clamp(0, 255)
      end
    end
    private_class_method :channel_blends

    def blend_channel(destination, source, mode)
      case mode
      when :normal then source
      when :multiply then source * destination
      when :screen then 1 - ((1 - source) * (1 - destination))
      when :overlay then destination <= 0.5 ? 2 * source * destination : 1 - (2 * (1 - source) * (1 - destination))
      when :darken then [source, destination].min
      when :lighten then [source, destination].max
      when :add then [source + destination, 1].min
      end
    end
    private_class_method :blend_channel

    def draw_line(image, x1, y1, x2, y2, color, width)
      dx = (x2 - x1).abs
      sx = x1 < x2 ? 1 : -1
      dy = -(y2 - y1).abs
      sy = y1 < y2 ? 1 : -1
      error = dx + dy
      loop do
        image.fill_rect(x1 - (width / 2), y1 - (width / 2), width, width, color)
        break if x1 == x2 && y1 == y2

        doubled = 2 * error
        if doubled >= dy
          error += dy
          x1 += sx
        end
        if doubled <= dx
          error += dx
          y1 += sy
        end
      end
    end
    private_class_method :draw_line
  end
end
