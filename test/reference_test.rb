# frozen_string_literal: true

require_relative "test_helper"

# Compares the operations with plain versions of them that calculate one pixel at a time with fractions.
class ReferenceTest < Test::Unit::TestCase
  OPAQUE = [255].freeze
  SOFT = [0, 37, 131, 211, 255].freeze

  test "rotation samples the image at the turned place of each pixel" do
    { [OPAQUE, "#ffffff"] => 7, [OPAQUE, [0, 0, 0, 0]] => 6, [SOFT, [90, 180, 20, 130]] => 5 }.each do |(alphas, background), width|
      image = noise(width, 9, alphas)
      outside = Tessel::Color.pack(background).bytes
      [1, 30, 45, 100, 135.5, 200, 271, -20].each do |degrees|
        cosine = Math.cos(degrees * Math::PI / 180)
        sine = Math.sin(degrees * Math::PI / 180)
        turned = Retouch::Operations.rotate(image, degrees, background:)
        assert_equal [(width * cosine.abs) + (9 * sine.abs), (width * sine.abs) + (9 * cosine.abs)].map(&:ceil), [turned.width, turned.height]
        assert_pixels(turned, "#{degrees} degrees, width #{width}") do |x, y|
          right = x + 0.5 - (turned.width / 2.0)
          down = y + 0.5 - (turned.height / 2.0)
          sample((right * cosine) + (down * sine) + (width / 2.0), (down * cosine) - (right * sine) + 4.5) do |column, row|
            column.between?(0, width - 1) && row.between?(0, 8) ? image[column, row] : outside
          end
        end
      end
    end
  end

  test "perspective samples the image at the projected place of each pixel" do
    [OPAQUE, SOFT].product([[0, 0, 11, 2, 12, 9, 1, 7.5], [3, 1, 9.25, 0, 7, 8, 5, 9], [0, 0, 12, 0, 12, 9, 0, 9]]).each do |alphas, corners|
      image = noise(12, 9, alphas)
      points = corners.each_slice(2).to_a
      sides = points.zip(points.rotate).map { |from, to| Math.hypot(to[0] - from[0], to[1] - from[1]) }
      # Each corner counts as much as the triangle of the other three is large.
      weights = points.each_index.map do |index|
        (x0, y0), (x1, y1), (x2, y2) = points.rotate(index + 1)
        ((x1 - x0) * (y2 - y0)) - ((y1 - y0) * (x2 - x0))
      end
      straight = Retouch::Operations.perspective(image, *corners)
      assert_equal [sides.values_at(0, 2).max.round, sides.values_at(1, 3).max.round], [straight.width, straight.height]
      assert_pixels(straight, corners.inspect) do |column, row|
        across = (column + 0.5) / straight.width
        down = (row + 0.5) / straight.height
        parts = [1 - across - down, across, down].zip(weights.values_at(0, 1, 3)).map { |share, weight| share * weight }
        x, y = points.values_at(0, 1, 3).transpose.map { |places| places.zip(parts).sum { |place, part| place * part } / parts.sum }
        sample(x, y) { |left, top| image[left.clamp(0, 11), top.clamp(0, 8)] }
      end
    end
  end

  test "resize weighs the pixels around each new one" do
    kernels = {
      bilinear: [1, ->(x) { 1 - x }],
      bicubic: [2, ->(x) { x < 1 ? (1.5 * (x**3)) - (2.5 * (x**2)) + 1 : (-0.5 * (x**3)) + (2.5 * (x**2)) - (4 * x) + 2 }],
      lanczos3: [3, ->(x) { x.zero? ? 1 : Math.sin(Math::PI * x) * Math.sin(Math::PI * x / 3) * 3 / ((Math::PI * x)**2) }]
    }
    # Odd sizes have no sums that end in exactly one half.
    [OPAQUE, SOFT].product(kernels.to_a, [[5, 3], [17, 13], [11, 9]]).each do |alphas, (filter, (reach, kernel)), (width, height)|
      image = noise(11, 7, alphas)
      weights = lambda do |source, target|
        wide = [source.fdiv(target), 1].max
        Array.new(target) do |index|
          middle = ((index + 0.5) * source / target) - 0.5
          near = (-40..60).filter_map { |place| [place.clamp(0, source - 1), kernel.call((middle - place).abs / wide)] if (middle - place).abs < reach * wide }
          total = near.sum(&:last)
          near.map { |place, weight| [place, weight / total] }
        end
      end
      across = weights.call(11, width)
      down = weights.call(7, height)
      # The columns are rounded before the rows are summed, and both steps can lie beyond the range of a byte.
      narrow = Array.new(7) { |y| across.map { |taps| round_premultiplied(taps.map { |x, weight| [image[x, y], weight] }) } }
      resized = Retouch::Operations.resize(image, "#{width}x#{height}!", filter:)
      height.times do |y|
        width.times do |x|
          *colors, alpha = Array.new(4) { |channel| down[y].sum { |row, weight| narrow[row][x][channel] * weight } }
          expected = alpha.round <= 0 ? [0, 0, 0, 0] : [*colors.map { |color| color * 255 / alpha.round.clamp(1, 255) }, alpha].map { |value| value.clamp(0, 255) }
          resized[x, y].zip(expected) { |actual, value| assert_in_delta value, actual, 0.51, "#{filter} #{width}x#{height} at #{x}, #{y}" }
        end
      end
    end
  end

  test "color operations calculate each channel" do
    image = noise(40, 15, SOFT)
    each_pixel = lambda do |result, &expected|
      image.bytes.bytes.each_slice(4).zip(result.bytes.bytes.each_slice(4)) do |(*color, alpha), (*actual, actual_alpha)|
        assert_equal alpha, actual_alpha
        expected.call(*color).zip(actual) { |value, channel| assert_in_delta value.clamp(0, 255), channel, 0.500001, color.inspect }
      end
    end
    gray = ->(red, green, blue) { (0.2126 * red) + (0.7152 * green) + (0.0722 * blue) }

    each_pixel.call(Retouch::Operations.grayscale(image)) { |*color| [gray.call(*color)] * 3 }
    each_pixel.call(Retouch::Operations.brightness(image, -50.5)) { |*color| color.map { |value| value - 50.5 } }
    each_pixel.call(Retouch::Operations.contrast(image, 1.7)) { |*color| color.map { |value| ((value - 127.5) * 1.7) + 127.5 } }
    each_pixel.call(Retouch::Operations.gamma(image, 1.8)) { |*color| color.map { |value| 255 * ((value / 255.0)**(1 / 1.8)) } }
    each_pixel.call(Retouch::Operations.levels(image, 20, 180, gamma: 0.6)) { |*color| color.map { |value| 255 * (((value - 20) / 160.0).clamp(0, 1)**(1 / 0.6)) } }
    [0.3, 2.5].each { |share| each_pixel.call(Retouch::Operations.saturate(image, share)) { |*color| color.map { |value| gray.call(*color) + ((value - gray.call(*color)) * share) } } }
    each_pixel.call(Retouch::Operations.tint(image, "#0a64c8", amount: 0.3)) { |*color| color.zip([10, 100, 200]).map { |value, tint| (value * 0.7) + (tint * 0.3) } }
    sepia = [[0.393, 0.769, 0.189], [0.349, 0.686, 0.168], [0.272, 0.534, 0.131]]
    each_pixel.call(Retouch::Operations.sepia(image, amount: 0.4)) { |*color| color.zip(sepia).map { |value, row| (value * 0.6) + (row.zip(color).sum { |weight, channel| weight * channel } * 0.4) } }
    assert_equal image.bytes.bytes.each_slice(4).flat_map { |*color, alpha| [*color, (alpha * 0.3).round] }, Retouch::Operations.opacity(image, 0.3).bytes.bytes

    # The hue is the angle of the color around the axis from black to white.
    hue = ->(red, green, blue) { Math.atan2(Math.sqrt(3) * (green - blue), (2 * red) - green - blue) * 180 / Math::PI }
    [50, 170, -100].each do |degrees|
      turned = Retouch::Operations.hue(image, degrees)
      image.bytes.bytes.each_slice(4).zip(turned.bytes.bytes.each_slice(4)) do |(*color, alpha), (*actual, actual_alpha)|
        assert_equal [color.minmax, alpha], [actual.minmax, actual_alpha]
        next if color.max - color.min < 100

        assert_in_delta 0, ((hue.call(*actual) - hue.call(*color) - degrees + 180) % 360) - 180, 5, [color, actual].inspect
      end
    end
  end

  test "colorblind changes the light of each color, not its number" do
    kinds = {
      protanopia: [[0.152286, 1.052583, -0.204868], [0.114503, 0.786281, 0.099216], [-0.003882, -0.048116, 1.051998]],
      deuteranopia: [[0.367322, 0.860646, -0.227968], [0.280085, 0.672501, 0.047413], [-0.011820, 0.042940, 0.968881]],
      tritanopia: [[1.255528, -0.076749, -0.178779], [-0.078411, 0.930809, 0.147602], [0.004733, 0.691367, 0.303900]]
    }
    light = ->(value) { value <= 10 ? value / 255.0 / 12.92 : (((value / 255.0) + 0.055) / 1.055)**2.4 }
    channel = ->(share) { 255 * (share <= 0.0031308 ? share * 12.92 : (1.055 * (share**(1 / 2.4))) - 0.055) }
    image = noise(20, 9, SOFT)
    6.times { |index| image[index, 0] = [index * 3, 14 - (index * 2), 3, 255] }
    kinds.each do |kind, matrix|
      image.bytes.bytes.each_slice(4).zip(Retouch::Operations.colorblind(image, kind).bytes.bytes.each_slice(4)) do |(*color, alpha), (*actual, actual_alpha)|
        assert_equal alpha, actual_alpha
        matrix.zip(actual) { |row, value| assert_in_delta channel.call(row.zip(color).sum { |weight, part| weight * light.call(part) }.clamp(0, 1)), value, 0.7, "#{kind} #{color}" }
      end
    end
  end

  test "blend modes follow the compositing of the W3C" do
    modes = {
      normal: ->(_, top) { top }, multiply: ->(below, top) { below * top }, screen: ->(below, top) { below + top - (below * top) },
      overlay: ->(below, top) { below <= 0.5 ? 2 * below * top : 1 - (2 * (1 - below) * (1 - top)) },
      darken: ->(below, top) { [below, top].min }, lighten: ->(below, top) { [below, top].max }, add: ->(below, top) { [below + top, 1].min }
    }
    below = noise(16, 12, SOFT)
    top = noise(12, 9, SOFT)
    modes.to_a.product([1, 0.37]).each do |(mode, blend), opacity|
      result = Retouch::Operations.overlay(below, top, x: 6, y: -2, mode:, opacity:)
      12.times do |y|
        16.times do |x|
          before = below[x, y]
          source = x >= 6 && y < 7 ? top[x - 6, y + 2] : [0, 0, 0, 0]
          upper = (source[3] * opacity).round / 255.0
          lower = before[3] / 255.0
          next assert_equal(before, result[x, y]) if upper.zero?

          alpha = upper + (lower * (1 - upper))
          colors = Array.new(3) do |channel|
            low = before[channel] / 255.0
            high = source[channel] / 255.0
            255 * ((upper * (1 - lower) * high) + (upper * lower * blend.call(low, high)) + ((1 - upper) * lower * low)) / alpha
          end
          [*colors, alpha * 255].zip(result[x, y]) { |value, actual| assert_in_delta value, actual, 0.500001, "#{mode} at #{x}, #{y}" }
        end
      end
    end
  end

  test "sharpen moves each color away from the blurred one" do
    [noise(9, 7, SOFT), noise(9, 7, OPAQUE)].each do |source|
      blurred = Retouch::Operations.blur(source, 1)
      sharp = Retouch::Operations.sharpen(source, 1, amount: 0.7)
      63.times do |index|
        x = index % 9
        y = index / 9
        *color, alpha = source[x, y]
        assert_equal alpha, sharp[x, y][3]
        next if alpha.zero?

        color.zip(blurred[x, y], sharp[x, y]) do |value, smooth, actual|
          assert_in_delta (value + (0.7 * (value - (smooth * blurred[x, y][3].fdiv(alpha))))).clamp(0, 255), actual, 0.500001
        end
      end
    end
  end

  test "pixelate fills each block with its mean color" do
    image = noise(11, 8, SOFT)
    blocks = Retouch::Operations.pixelate(image, 3)
    assert_pixels(blocks, "blocks", 0.500001) do |x, y|
      left = x / 3 * 3
      top = y / 3 * 3
      area = (left...[left + 3, 11].min).to_a.product((top...[top + 3, 8].min).to_a)
      mix(area.map { |column, row| [image[column, row], 1.0 / area.length] })
    end
  end

  test "normalmap finds the slopes with the Sobel filter" do
    image = noise(7, 6, OPAQUE)
    grays = Retouch::Operations.grayscale(image)
    [true, false].product([10, -3]).each do |tile, height|
      map = Retouch::Operations.normalmap(image, height:, tile:)
      42.times do |index|
        x = index % 7
        y = index / 7
        gray = ->(right, down) { tile ? grays[(x + right) % 7, (y + down) % 6][0] : grays[(x + right).clamp(0, 6), (y + down).clamp(0, 5)][0] }
        sides = [[-1, 1], [0, 2], [1, 1]]
        slope_x = sides.sum { |step, weight| (gray.call(1, step) - gray.call(-1, step)) * weight } * height / 255.0 / 8
        slope_y = sides.sum { |step, weight| (gray.call(step, 1) - gray.call(step, -1)) * weight } * height / 255.0 / 8
        length = Math.sqrt((slope_x**2) + (slope_y**2) + 1)
        [-slope_x, slope_y, 1].zip(map[x, y]) { |part, actual| assert_in_delta ((part / length) + 1) * 127.5, actual, 0.500001 }
        assert_equal 255, map[x, y][3]
      end
    end
  end

  test "arrows cover what is within half of their width" do
    [[4, 5, 25, 17, 3, 12], [25, 17, 4, 5, 1, 8], [-6, 9, 20, 9, 4, 0], [12, -5, 12, 40, 2, 9], [-4, -30, 20, 18, 3, 6], [26, 50, 2, -9, 2, 7], [28, 3, 28, 3, 6, 5], [3, 20, 33, 20, 2, 10]].each do |x1, y1, x2, y2, width, head|
      angle = Math.atan2(y2 - y1, x2 - x1)
      sides = head.zero? || [x1, y1] == [x2, y2] ? [] : [0.8, -0.8].map { |turn| [x2, y2, x2 + (Math.cos(angle + (turn * Math::PI)) * head), y2 + (Math.sin(angle + (turn * Math::PI)) * head)] }
      image = Retouch::Operations.arrow(Tessel::Image.new(30, 22), x1, y1, x2, y2, "#ffffff", width:, head:)
      22.times do |y|
        30.times do |x|
          near = [[x1, y1, x2, y2], *sides].map do |from_x, from_y, to_x, to_y|
            along = to_x - from_x
            up = to_y - from_y
            length = (along**2) + (up**2)
            part = length.zero? ? 0 : (((x - from_x) * along) + ((y - from_y) * up)).fdiv(length).clamp(0, 1)
            Math.hypot(x - from_x - (part * along), y - from_y - (part * up))
          end
          assert_in_delta (((width + 1) / 2.0) - near.min).clamp(0, 1) * 255, image[x, y][3], 0.500001, "#{[x1, y1, x2, y2]} at #{x}, #{y}"
        end
      end
    end
  end

  test "arrows cover an image of one column as they cover a wider one" do
    draw = ->(width, column) { Retouch::Operations.arrow(Tessel::Image.new(width, 9), column, 1, column, 7, width: 2, head: 3) }
    assert_equal((0...9).map { |y| draw.call(11, 5)[5, y] }, (0...9).map { |y| draw.call(1, 0)[0, y] })
  end

  test "ellipses cover the part of each pixel that is inside" do
    [[3, 2, 13, 9, 2], [-4, 5, 16, 14, 3], [6, 3, 5, 4, 2], [2, 2, 9, 9, nil]].each do |left, top, width, height, line_width|
      options = line_width ? { line_width: } : { fill: true }
      image = Retouch::Operations.ellipse(Tessel::Image.new(20, 16), left, top, width, height, "#ffffff", **options)
      radii = [[width / 2.0, height / 2.0]]
      radii << radii[0].map { |radius| radius - line_width } if line_width && 2 * line_width < [width, height].min
      16.times do |y|
        20.times do |x|
          # Eight lines through each row of pixels, and the part of the pixel between the two edges on each.
          outer, inner = radii.map do |across, down|
            Array.new(8) do |line|
              distance = (y + ((line + 0.5) / 8) - top - (height / 2.0)) / down
              next 0 if distance.abs >= 1

              half = across * Math.sqrt(1 - (distance**2))
              middle = left + (width / 2.0)
              [[middle + half, x + 1].min - [middle - half, x].max, 0].max
            end.sum / 8
          end
          assert_in_delta (outer - (inner || 0)) * 255, image[x, y][3], 0.500001, "#{width}x#{height} at #{x}, #{y}"
        end
      end
    end
  end

  test "round corners cover the part of each pixel within the radius" do
    [[15, 11, 4], [15, 11, 9], [8, 12, 4]].each do |width, height, radius|
      image = noise(width, height, SOFT)
      rounded = Retouch::Operations.round(image, radius)
      radius = [radius, width / 2.0, height / 2.0].min
      height.times do |y|
        width.times do |x|
          across, down = [[x, width], [y, height]].map { |place, side| [radius - place - 0.5, place + 0.5 - (side - radius), 0].max }
          cover = across.zero? || down.zero? ? 1 : (radius + 0.5 - Math.hypot(across, down)).clamp(0, 1)
          alpha = (image[x, y][3] * cover).round
          expected = alpha.zero? && cover < 1 ? [0, 0, 0, 0] : [*image[x, y].first(3), alpha]
          assert_equal expected, rounded[x, y], "#{width}x#{height} at #{x}, #{y}"
        end
      end
    end
  end

  test "gradients run along their angle through the middle of the image" do
    from = [10, 250, 0, 255]
    to = [200, 30, 90, 55]
    [0, 90, 180, 33, 135, 200, -70].each do |degrees|
      image = Retouch::Operations.background(Tessel::Image.new(14, 9), from, to, angle: degrees)
      right = Math.sin(degrees * Math::PI / 180)
      down = -Math.cos(degrees * Math::PI / 180)
      length = (14 * right.abs) + (9 * down.abs)
      9.times do |y|
        14.times do |x|
          share = 0.5 + ((((x - 6.5) * right) + ((y - 4) * down)) / length)
          from.zip(to, image[x, y]) { |first, second, actual| assert_in_delta first + ((second - first) * share), actual, 0.65, "#{degrees} degrees at #{x}, #{y}" }
        end
      end
    end
  end

  test "spritesheets put each image where the shorter side of a free place fits best" do
    random = Random.new(4)
    20.times do |round|
      gap = round % 3
      sizes = Array.new(7) { [random.rand(1..14), random.rand(1..14)] }
      width = 20 + gap
      height = sizes.sum(&:last) + (gap * sizes.length)
      placed = []
      expected = Array.new(sizes.length)
      sizes.each_with_index.sort_by { |(across, down), index| [-across * down, -[across, down].max, index] }.each do |(across, down), index|
        free = free_places(width, height, placed).select { |left, top, right, bottom| right - left >= across + gap && bottom - top >= down + gap }
        left, top = free.min_by { |x, y, right, bottom| [right - x - across, bottom - y - down].minmax.then { |short, long| [short, y, x, long] } }
        placed << [left, top, left + across + gap, top + down + gap]
        expected[index] = [left, top]
      end
      _, cells = Retouch::Operations.spritesheet(sizes.map { |size| Tessel::Image.new(*size) }, max_width: 20, gap:)
      assert_equal(expected, cells.map { |cell| cell.values_at(:x, :y) }, sizes.inspect)
    end
  end

  test "trim and transparent compare every channel with the limit" do
    color = [100, 60, 200, 180]
    random = Random.new(2)
    [0, 5].product([*1..20]).each do |fuzz, _|
      pixels = Array.new(99) do
        if random.rand(12).zero?
          color.map { |channel| channel + (random.rand(4).zero? ? [-fuzz - 1, -fuzz, fuzz, fuzz + 1].sample(random:) : 0) }
        else
          color
        end
      end
      close = pixels.map { |pixel| pixel.zip(color).all? { |one, other| (one - other).abs <= fuzz } }
      image = Tessel::Image.from_rgba(11, 9, pixels.flatten.pack("C*"))
      assert_equal pixels.zip(close).flat_map { |pixel, clear| clear ? [0, 0, 0, 0] : pixel }, Retouch::Operations.transparent(image, color, fuzz:).bytes.bytes

      rows, columns = close.each_index.reject { |index| close[index] }.map { |index| index.divmod(11) }.transpose
      box = rows ? image.crop(columns.min, rows.min, columns.max - columns.min + 1, rows.max - rows.min + 1) : image
      trimmed = Retouch::Operations.trim(image, color:, fuzz:)
      assert_equal [box.width, box.height, box.bytes], [trimmed.width, trimmed.height, trimmed.bytes]
    end
  end

  private

  def noise(width, height, alphas)
    @random ||= Random.new(1)
    Tessel::Image.from_rgba(width, height, Array.new(width * height) { [*@random.bytes(3).bytes, alphas.sample(random: @random)] }.flatten.pack("C*"))
  end

  # The color at a point, between the middles of the four pixels around it.
  # The largest empty rectangles, from every pair of edges.
  def free_places(width, height, placed)
    edges = [[0, *placed.map { |place| place[2] }], [0, *placed.map { |place| place[3] }], [width, *placed.map { |place| place[0] }], [height, *placed.map { |place| place[1] }]].map(&:uniq)
    empty = edges[0].product(*edges.drop(1)).select do |left, top, right, bottom|
      left < right && top < bottom && placed.none? { |place| place[0] < right && place[2] > left && place[1] < bottom && place[3] > top }
    end
    empty.reject { |one| empty.any? { |other| other != one && other[0] <= one[0] && other[1] <= one[1] && other[2] >= one[2] && other[3] >= one[3] } }
  end

  def sample(x, y)
    left = x - 0.5
    top = y - 0.5
    mix([0, 1].product([0, 1]).map { |across, down| [yield(left.floor + across, top.floor + down), (1 - across - (left % 1)).abs * (1 - down - (top % 1)).abs] })
  end

  # The mean of colors, which count as much as they are opaque.
  def mix(parts)
    alpha = parts.sum { |pixel, weight| pixel[3] * weight }
    [*Array.new(3) { |channel| alpha.zero? ? 0 : parts.sum { |pixel, weight| pixel[channel] * pixel[3] * weight } / alpha }, alpha]
  end

  def round_premultiplied(parts)
    Array.new(4) { |channel| parts.sum { |pixel, weight| (channel == 3 ? 255 : pixel[channel]) * pixel[3] / 255.0 * weight }.round.clamp(0, 255) }
  end

  # A color counts as much as it is opaque here too.
  def assert_pixels(image, name, tolerance = 0.8)
    image.height.times do |y|
      image.width.times do |x|
        *expected, alpha = yield(x, y)
        *actual, actual_alpha = image[x, y]
        assert_in_delta alpha, actual_alpha, tolerance, "#{name}: alpha at #{x}, #{y}"
        expected.zip(actual) { |value, channel| assert_operator (value - channel).abs * [alpha, 128].min / 128, :<=, tolerance, "#{name}: color at #{x}, #{y}, #{value} and #{channel}" }
      end
    end
  end
end
