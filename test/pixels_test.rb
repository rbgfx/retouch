# frozen_string_literal: true

require_relative "test_helper"

# Single pixels at the edges of images and of the ranges of colors.
class PixelsTest < Test::Unit::TestCase
  Operations = Retouch::Operations

  def noise(width, height, seed = 1, opaque: true)
    pixels = Random.new(seed).bytes(width * height * 4).unpack("N*")
    pixels.map! { |pixel| pixel | 255 } if opaque
    Tessel::Image.from_rgba(width, height, pixels.pack("N*"))
  end

  def row(*pixels) = Tessel::Image.from_rgba(pixels.length, 1, pixels.flatten.pack("C*"))

  def numbers(image) = image.bytes.unpack("N*")

  def same(expected, actual, message = nil) = assert_equal([expected.width, expected.height, expected.bytes], [actual.width, actual.height, actual.bytes], message)

  def fails(error, message, &)
    assert_equal message, assert_raise(error, message, &).message
  end

  test "strong changes of colors stay within the range of a channel" do
    [true, false].each do |opaque|
      image = noise(16, 16, opaque:)
      alphas = numbers(image).map { |pixel| pixel & 255 }
      assert_equal alphas.map { |alpha| 0xffffff00 | alpha }, numbers(Operations.brightness(image, 255))
      assert_equal alphas, numbers(Operations.brightness(image, -255))
      contrast = image.bytes.bytes.each_slice(4).flat_map { |*color, alpha| [*color.map { |value| (((value - 127.5) * 10) + 127.5).round.clamp(0, 255) }, alpha] }
      assert_equal contrast, Operations.contrast(image, 10).bytes.bytes
      yellow = image.bytes.bytes.each_slice(4).flat_map { |red, green, blue, alpha| [((red + 255) * 0.5).round, ((green + 255) * 0.5).round, (blue * 0.5).round, alpha] }
      assert_equal yellow, Operations.tint(image, "#ffff00", amount: 0.5).bytes.bytes
    end
    assert_equal [255, 255, 239, 255], Operations.sepia(row([255] * 4))[0, 0]
    assert_equal([[1, 2, 3, 128], [4, 5, 6, 50], [7, 8, 9, 0]], Operations.opacity(row([1, 2, 3, 255], [4, 5, 6, 100], [7, 8, 9, 1]), 0.5).bytes.bytes.each_slice(4).map { |*color, alpha| [*color, alpha == 1 ? 0 : alpha] })
    # Half of a gray level goes up.
    assert_equal [50, 50, 50, 255], Operations.grayscale(row([3, 45, 231, 255]))[0, 0]
  end

  test "normalize and threshold count every pixel that is not clear" do
    pair = row([100, 100, 100, 1], [101, 101, 101, 255])
    assert_equal [0x00000001, 0xffffffff], numbers(Operations.normalize(pair))
    assert_equal [0x00000001, 0xffffffff], numbers(Operations.threshold(pair))
    assert_equal([[0, 0, 0, 255], [255] * 4], [127, 128].map { |gray| Operations.threshold(row([gray, gray, gray, 255]))[0, 0] })

    # The level with the largest variance between two groups, found with the sums of squares.
    12.times do |seed|
      random = Random.new(seed)
      grays = Array.new(40) { [random.rand(20..90), random.rand(60..250)].sample(random:) }
      spread = ->(group) { group.sum { |gray| (gray - group.sum.fdiv(group.length))**2 } }
      inner = (1..255).to_h { |level| [level, grays.partition { |gray| gray < level }.reject(&:empty?).sum(&spread).round(6)] }
      best = inner.select { |_, sum| sum == inner.values.min }.keys
      level = (best.first + best.last) / 2
      assert_equal grays.map { |gray| gray < level ? 0 : 255 }, numbers(Operations.threshold(row(*grays.map { |gray| [gray, gray, gray, 255] }))).map { |pixel| pixel >> 24 }, seed.to_s
    end
  end

  test "diff looks at each channel alone" do
    4.times do |channel|
      [0, 100, 254].each do |value|
        color = [50, 60, 70, 80].tap { |list| list[channel] = value }
        other = color.dup.tap { |list| list[channel] += 1 }
        before, after = [color, other].map { |pixel| row([1, 2, 3, 4], pixel, [5, 6, 7, 8]) }
        result = Operations.diff(before, after, color: "#010203")
        assert_equal [1, 3, 1.0 / 3, [0, 0x010203ff, 0]], [*result.values_at(:pixels, :total, :rate), numbers(result[:image])], [channel, value].inspect
        assert_equal 1, Operations.diff(after, before, threshold: 0.9)[:pixels]
        assert_equal 0, Operations.diff(before, after, threshold: 1)[:pixels]
      end
    end
    assert_equal 12, Operations.diff(noise(3, 4), noise(3, 4))[:total]
  end

  test "clear pixels lose their hidden colors where neighbors mix" do
    hidden = Tessel::Image.from_rgba(6, 6, ([9, 8, 7, 0] * 36).pack("C*"))
    { blur: [1], pixelate: [2], resize: ["4x4"] }.each do |name, arguments|
      assert_equal [0], numbers(Operations.public_send(name, hidden, *arguments)).uniq, name.to_s
    end
    edge = row([9, 8, 7, 0], [200, 100, 50, 255])
    assert_equal 0, numbers(Operations.sharpen(edge, 1)).first
    assert_equal [0, 0xc86432ff], numbers(Operations.transparent(edge, [9, 8, 7, 0]))
    assert_equal [0], numbers(Operations.transparent(row([10, 0, 0, 0]), [10, 0, 0, 0]))
  end

  test "info finds a translucent pixel at any place" do
    [0, 16_383, 16_384, 32_767, 39_999].each do |place|
      pixels = [0xffffffff] * 40_000
      pixels[place] = 0xfffffffe
      assert_equal true, Operations.info(Tessel::Image.from_rgba(200, 200, pixels.pack("N*")))[:alpha], place.to_s
    end
    assert_equal false, Operations.info(Tessel::Image.new(200, 200, fill: "#000000"))[:alpha]
  end

  test "palette joins the groups that change the squared distances least" do
    6.times do |seed|
      random = Random.new(seed)
      colors = Array.new(12) { random.bytes(3).bytes }
      groups = colors.map { |color| [color] * random.rand(1..40) }
      image = row(*groups.flatten(1).map { |color| [*color, random.rand(1..255)] }.shuffle(random:))
      spread = ->(group) { group.transpose.sum { |channel| (mean = channel.sum.fdiv(channel.length)) && channel.sum { |value| (value - mean)**2 } } }
      while groups.length > 4
        one, other = groups.combination(2).min_by { |pair| spread.call(pair.flatten(1)) - pair.sum(&spread) }
        groups = (groups - [one, other]) << (one + other)
      end
      total = image.width
      expected = groups.map { |group| [group.length.fdiv(total).round(4), group.tally.map { |color, count| [count, color] }.max.last] }.sort_by { |share, color| [-share, color] }
      assert_equal expected.map { |share, color| { color: "##{color.pack("C3").unpack1("H*")}", share: } }, Operations.palette(image, colors: 4)
    end
  end

  test "resize covers an area and cuts what is left over at the side of the gravity" do
    [[20, 10], [10, 20]].each do |width, height|
      image = noise(width, height)
      wide = width > height
      cut = ->(place) { wide ? image.crop(place, 0, 10, 10) : image.crop(0, place, 10, 10) }
      offset = ->(place) { "10x10^#{(wide ? [place, 0] : [0, place]).map { |side| "+#{side}".sub("+-", "-") }.join}" }
      { center: 5, north_west: 0, south_east: 10 }.each { |gravity, place| same cut.call(place), Operations.resize(image, "10x10^", filter: :nearest, gravity:), gravity.to_s }
      { 3 => 3, 30 => 10, -4 => 0 }.each { |given, place| same cut.call(place), Operations.resize(image, offset.call(given), filter: :nearest, gravity: :south_east), given.to_s }
    end
    # One offset is enough for crop to leave the gravity out.
    image = noise(12, 10)
    { "5x4+3+0" => [3, 0], "5x4+0+2" => [0, 2], "5x4" => [7, 6] }.each { |geometry, (x, y)| same image.crop(x, y, 5, 4), Operations.crop(image, geometry, gravity: :south_east), geometry }
  end

  test "a turn by nearly a right angle keeps the image" do
    [[7, 4], [4, 7]].each do |width, height|
      image = Tessel::Image.new(width, height, fill: "#336699")
      [90, 270].each do |angle|
        turned = Operations.rotate(image, angle + 1e-9)
        same Tessel::Image.new(height, width, fill: "#336699"), Operations.rotate(image, angle)
        assert_in_delta width * height * 255, numbers(turned).sum { |pixel| pixel & 255 }, width * height * 5
        assert_equal [0x336699], numbers(turned).filter_map { |pixel| pixel >> 8 if pixel.anybits?(255) }.uniq
      end
    end
  end

  test "perspective reads no pixels from outside of the image" do
    image = Tessel::Image.new(12, 10, fill: "#336699")
    [[0, 0, 11.6, 0.2, 12, 10, 0.3, 9.8], [0.2, 0.3, 12, 0, 11.7, 9.8, 0, 10]].each do |corners|
      assert_equal [0x336699ff], numbers(Operations.perspective(image, *corners)).uniq
    end
    dot = Operations.perspective(image, 1, 1, 1.3, 1, 1.3, 1.3, 1, 1.3)
    assert_equal [1, 1], [dot.width, dot.height]
    [[-0.1, 0, 9, 0, 9, 9, 0, 9], [0, -0.1, 9, 0, 9, 9, 0, 9], [0, 0, 12.1, 0, 9, 9, 0, 9], [0, 0, 9, 0, 9, 10.1, 0, 9]].each do |corners|
      fails(ArgumentError, "the corners must be inside of the image, which has 12x10 pixels") { Operations.perspective(image, *corners) }
    end
  end

  test "overlays may hang out over every side" do
    image = noise(8, 6)
    source = noise(4, 3, 2)
    [-5, -4, -1, 0, 3, 5, 7, 8].product([-4, -3, -1, 0, 4, 5, 6]).each do |x, y|
      same image.dup.blit(source, x, y), Operations.overlay(image, source, x:, y:), [x, y].inspect
    end
  end

  test "outlines as thick as half of a shape fill it" do
    canvas = Tessel::Image.new(12, 9, fill: "#ffffff")
    %i[rect ellipse].each do |name|
      filled = Operations.public_send(name, canvas, 1, 1, 9, 5, "#ff000080", fill: true)
      same filled, Operations.public_send(name, canvas, 1, 1, 9, 5, "#ff000080", line_width: 3), name.to_s
      ring = Operations.public_send(name, canvas, 1, 1, 9, 5, "#ff000080", line_width: 2)
      assert_operator ring[5, 3][1], :>, filled[5, 3][1], name.to_s
    end
  end

  test "round corners are at most half of the shorter side" do
    [[4, 11], [11, 4]].each do |width, height|
      image = noise(width, height)
      same Operations.round(image, 2), Operations.round(image, 50)
    end
  end

  test "a shadow far away from the image needs room between them" do
    image = Tessel::Image.new(4, 4, fill: "#0000ff")
    { [10, -10] => [17, 17, 0, 13, 12, 5], [-10, 10] => [17, 17, 13, 0, 5, 12] }.each do |(x, y), (width, height, left, top, middle_x, middle_y)|
      result = Operations.shadow(image, 1, color: "#ff000080", x:, y:)
      assert_equal [width, height], [result.width, result.height]
      assert_equal image.bytes, result.crop(left, top, 4, 4).bytes
      shades = numbers(result).reject { |pixel| pixel == 0x0000ffff || pixel.nobits?(255) }
      assert_equal [0xff0000], shades.map { |pixel| pixel >> 8 }.uniq
      assert_in_delta 16 * 128, shades.sum { |pixel| pixel & 255 }, 25
      assert_equal shades.max, numbers(result)[(middle_y * width) + middle_x]
    end

    # Each alpha is the weighted sum of its neighbors.
    spots = noise(5, 4, 3, opaque: false)
    rows, spread = Retouch::Kernels::Convolve.spread_alpha(spots, 0.8)
    range = 0..(2 * spread)
    weights = (-spread..spread).map { |offset| Math.exp(-(offset**2) / (2 * 0.64)) }
    expected = Array.new(4 + (2 * spread)) do |y|
      Array.new(5 + (2 * spread)) do |x|
        4.times.sum { |row| 5.times.sum { |column| spots[column, row][3] * (weights[y - row] || 0) * (weights[x - column] || 0) * (range.cover?(y - row) && range.cover?(x - column) ? 1 : 0) } } / (weights.sum**2)
      end
    end
    rows.flatten.zip(expected.flatten).each { |actual, exact| assert_in_delta exact, actual, 0.502 }
  end

  test "gradients reach both colors in large images" do
    tall = Operations.background(Tessel::Image.new(1, 3000), "#000000", "#ffffff")
    assert_equal [[0, 0, 0, 255], [255] * 4], [tall[0, 0], tall[0, 2999]]
    wide = Operations.background(Tessel::Image.new(3000, 1), "#000000", "#ffffff", angle: 270)
    assert_equal [[255] * 4, [0, 0, 0, 255]], [wide[0, 0], wide[2999, 0]]
  end

  test "text keeps its padding from the edge and has its background behind it" do
    font = Glyphic.default
    size = font.line_height
    width, height = font.measure("Hi")
    canvas = Tessel::Image.new(80, 50, fill: "#ffffff")
    { north_west: [5, 5], south_east: [80 - width - 5, 50 - height - 5], center: [80 - width, 50 - height].map { |room| (room / 2.0).round } }.each do |at, (x, y)|
      placed = Operations.text(canvas, "Hi", at:, size:, padding: 5, background: "#ff0000", color: "#0000ff")
      same Operations.text(canvas.dup.fill_rect(x - 5, y - 5, width + 10, height + 10, "#ff0000"), "Hi", x:, y:, size:, color: "#0000ff"), placed, at.to_s
    end
    outlined = ->(**options) { Operations.text(canvas, "Hi", x: 9, y: 9, color: "#0000ff", outline: "#ff0000", **options) }
    # The outline is a twelfth of the size unless told otherwise, and at least one pixel of the font.
    same outlined.call(size: size * 6, outline_width: size / 2), outlined.call(size: size * 6)
    same outlined.call(size:, outline_width: 1), outlined.call(size:)
    same outlined.call(size: size * 4, outline_width: 4), outlined.call(size: size * 4, outline_width: 1)
    assert_not_equal outlined.call(size: size * 4, outline_width: 8).bytes, outlined.call(size: size * 4, outline_width: 4).bytes
    # A box of text has room for the outline.
    same outlined.call(size:, outline_width: 3), outlined.call(size:, outline_width: 3, width: 60)
  end

  test "badges have large letters in black or white, whichever can be read" do
    canvas = Tessel::Image.new(80, 80)
    letters = ->(color) { numbers(Operations.badge(canvas, "8", 40, 40, color, size: 64)).tally.slice(0x000000ff, 0xffffffff).max_by(&:last).first }
    { "#ffff00" => 0x000000ff, "#90a0ff" => 0x000000ff, "#0000ff" => 0xffffffff, "#8080ff" => 0xffffffff, "#e11d48" => 0xffffffff }.each { |color, letter| assert_equal letter, letters.call(color), color }

    badge = Operations.badge(canvas, "8", 40, 40, "#e11d48", size: 64)
    ink = numbers(badge).each_slice(80).map { |line| line.each_index.select { |x| line[x] == 0xffffffff } }
    rows = ink.each_index.reject { |y| ink[y].empty? }
    assert_in_delta 64 * 0.46, rows.last - rows.first + 1, 3
    assert_in_delta 39.5, rows.minmax.sum / 2.0, 1.5
    assert_in_delta 39.5, ink.flatten.minmax.sum / 2.0, 1.5
    assert_equal [225, 29, 72, 255], badge[40, 12]
  end

  test "montages keep the rows with labels apart" do
    images = [[30, 20], [20, 11], [34, 6], [40, 9]].each_with_index.map { |(width, height), seed| noise(width, height, seed) }
    names = %w[Width l a.png 7]
    sheet = Operations.montage(images, columns: 2, gap: 3, labels: names, background: "#ffffff")
    expected = Tessel::Image.new(77, 62, fill: "#ffffff")
    [[0, 0, 34, 20], [37, 0, 40, 20], [0, 38, 34, 9], [37, 38, 40, 9]].each_with_index do |(left, top, width, height), index|
      image = images[index]
      expected.blit(image, left + ((width - image.width) / 2), top + ((height - image.height) / 2))
      expected.fill_rect(left, top + height, width, 15, [0, 0, 0, 192], blend: :alpha)
      expected = Operations.text(expected, names[index], x: left + 3, y: top + height + 3, size: 9)
    end
    same expected, sheet
  end

  test "a frame is resized like a single image whichever byte changed" do
    [[12, 6], [12, 20], [9, 5]].each do |width, target|
      before = noise(width, 4)
      (width * 4 * 4).times do |index|
        next if index % 4 == 3

        after = Tessel::Image.from_rgba(width, 4, before.bytes.dup.tap { |bytes| bytes.setbyte(index, bytes.getbyte(index) ^ 255) })
        resizer = Operations::FrameResizer.new("#{target}x3!", filter: :bilinear)
        resizer.call(before)
        same Operations.resize(after, "#{target}x3!", filter: :bilinear), resizer.call(after), "#{width} to #{target}, byte #{index}"
      end
    end
    resizer = Operations::FrameResizer.new("5x5!")
    [noise(12, 4), noise(12, 4), noise(8, 6), noise(12, 4, opaque: false), noise(12, 4)].each { |image| same Operations.resize(image, "5x5!"), resizer.call(image) }
  end
end
