# frozen_string_literal: true

require_relative "test_helper"

# The command hands every number on as text, and operations check their numbers themselves.
class NumbersTest < Test::Unit::TestCase
  def image = @image ||= Tessel::Image.from_rgba(12, 10, Random.new(4).bytes(12 * 10 * 4))

  # Some operations are quicker for opaque images.
  def opaque = @opaque ||= Tessel::Image.from_rgba(12, 10, image.bytes.unpack("N*").map { |pixel| pixel | 255 }.pack("N*"))

  def small = @small ||= Tessel::Image.new(4, 3, fill: "#20c040")

  def call(name, first, arguments, options)
    result = Retouch::Operations.public_send(name, first, *arguments, **options)
    result = result.first if name == :spritesheet
    result.is_a?(Tessel::Image) ? [result.width, result.height, result.bytes] : result.to_s
  end

  test "operations take their numbers as text" do
    text = ->(value) { value.is_a?(Numeric) ? value.to_s : value }
    {
      brightness: [[20]], contrast: [[1.5]], gamma: [[1.2]], saturate: [[0.5]], hue: [[30]], opacity: [[0.5]],
      levels: [[40, 200], { gamma: 1.5 }], normalize: [[], { clip: 0.1 }], threshold: [[99.5]], sepia: [[], { amount: 0.5 }], tint: [["#ff0000"], { amount: 0.5 }],
      blur: [[1.2]], sharpen: [[1], { amount: 2.5 }], pixelate: [[3]], normalmap: [[], { height: 4.5 }], palette: [[], { colors: 3 }],
      rotate: [[30.5]], perspective: [[1, 2, 11, 1, 10, 9, 2, 8.5]], pad: [[2]], extend: [[15, 14]], border: [[2]], trim: [[], { fuzz: 200 }], transparent: [["#808080"], { fuzz: 120 }],
      overlay: [[small], { x: 1, y: 2, opacity: 0.5 }], watermark: [[small], { margin: 2, gravity: "north-west" }],
      rect: [[1, 2, 9, 7], { line_width: 2 }], ellipse: [[1, 2, 9, 7], { line_width: 2 }], arrow: [[1, 2, 9, 7], { width: 2, head: 4.5 }],
      round: [[3]], shadow: [[1.5], { x: 1, y: 3 }], background: [["#ff0000", "#0000ff"], { angle: 45 }], badge: [[7, 6, 5], { size: 9 }],
      text: [["Hi"], { x: 2, y: 3, size: 14, padding: 1, background: "#ff0000", outline: "#00ff00", outline_width: 2, width: 30 }]
    }.each do |name, (arguments, options)|
      options ||= {}
      assert_equal call(name, image, arguments, options), call(name, image, arguments.map(&text), options.transform_values(&text)), name.to_s
    end
    assert_equal call(:text, image, ["AB"], { x: 2, vertical: true, height: 40, size: 14 }), call(:text, image, ["AB"], { x: "2", vertical: true, height: "40", size: "14" })
    {
      append: { gap: 2, direction: :horizontal }, montage: { columns: 1, gap: 2 }, spritesheet: { max_width: 12, gap: 2 }
    }.each do |name, options|
      assert_equal call(name, [image, small], [], options), call(name, [image, small], [], options.transform_values(&:to_s)), name.to_s
    end
    assert_equal call(:montage, [small] * 3, [], { columns: 2 }), call(:montage, [small] * 3, [], { cols: "2" })
    assert_equal call(:diff, image, [opaque], { threshold: 99.5 }), call(:diff, image, [opaque], { threshold: "99.5" })
    # An image, a list of them, and a mode may come in another form too.
    assert_equal call(:append, [small], [], {}), call(:append, small, [], {})
    assert_equal call(:overlay, image, [small], { mode: :multiply }), call(:overlay, image, [small], { mode: "multiply" })
  end

  test "operations say which numbers they take" do
    infinite = Float::INFINITY
    unknown = Float::NAN
    # Each number has the message, the numbers that are just good enough, and some that are not.
    [
      [:brightness, "brightness must be between -255 and 255", [-255, 255], [-256, 256, nil], ->(value) { [value] }],
      [:contrast, "contrast must be between 0 and 10", [0, 10], [-0.1, 10.1, nil], ->(value) { [value] }],
      [:saturate, "saturation must be between 0 and 10", [0, 10], [-0.1, 10.1, nil], ->(value) { [value] }],
      [:gamma, "gamma must be positive and at most 10", [0.01, 10], [0, -1, 10.1, nil], ->(value) { [value] }],
      [:opacity, "opacity must be between 0 and 1", [0, 1], [-0.1, 1.1, nil], ->(value) { [value] }],
      [:hue, "value must be finite", [-720, 720], [infinite, unknown], ->(value) { [value] }],
      [:sepia, "sepia amount must be between 0 and 1", [0, 1], [-0.1, 1.1, infinite], ->(value) { [{ amount: value }] }],
      [:tint, "tint amount must be between 0 and 1", [0, 1], [-0.1, 1.1, infinite], ->(value) { ["#ffffff", { amount: value }] }],
      [:levels, "levels must be between 0 and 255, with black below white", [0, 199.5], [-0.1, 200, 201], ->(value) { [value, 200] }],
      [:levels, "levels must be between 0 and 255, with black below white", [100.5, 255], [100, 255.1], ->(value) { [100, value] }],
      [:normalize, "clip must be at least 0 and below 0.5", [0, 0.49], [-0.1, 0.5, unknown], ->(value) { [{ clip: value }] }],
      [:threshold, "threshold must be between 0 and 255", [0, 255], [-0.1, 255.1], ->(value) { [value] }],
      [:blur, "sigma must be positive and at most 100", [0.1, 100], [0, -1, 100.1, infinite, unknown], ->(value) { [value] }],
      [:sharpen, "sharpen amount must be between 0 and 10", [0, 10], [-0.1, 10.1, infinite, unknown], ->(value) { [1, { amount: value }] }],
      [:pixelate, "pixel size must be positive", [1], [0, -1], ->(value) { [value] }],
      [:normalmap, "normal map height must be finite", [-5, 0], [infinite, unknown], ->(value) { [{ height: value }] }],
      [:palette, "colors must be between 1 and 32", [1, 32], [0, 33], ->(value) { [{ colors: value }] }],
      [:rotate, "degrees must be finite", [-720, 0.1], [infinite, unknown], ->(value) { [value] }],
      [:pad, "padding must not be negative", [0], [-1], ->(value) { [value] }],
      [:extend, "canvas dimensions must be positive", [12], [0, -1], ->(value) { [value, 10] }],
      [:extend, "canvas dimensions must be positive", [10], [0, -1], ->(value) { [12, value] }],
      [:extend, "canvas cannot be smaller than image", [12], [11], ->(value) { [value, 10] }],
      [:extend, "canvas cannot be smaller than image", [10], [9], ->(value) { [12, value] }],
      [:border, "border width must be positive", [1], [0, -1], ->(value) { [value] }],
      [:trim, "fuzz must be between 0 and 255", [0, 255], [-1, 256], ->(value) { [{ fuzz: value }] }],
      [:transparent, "fuzz must be between 0 and 255", [0, 255], [-1, 256], ->(value) { ["#ffffff", { fuzz: value }] }],
      [:overlay, "opacity must be between 0 and 1", [0, 1], [-0.1, 1.1, infinite, unknown], ->(value) { [small, { opacity: value }] }],
      [:rect, "rectangle dimensions must be positive", [1], [0, -1], ->(value) { [0, 0, value, 5] }],
      [:rect, "rectangle dimensions must be positive", [1], [0, -1], ->(value) { [0, 0, 5, value] }],
      [:rect, "rectangle line width must be positive", [1], [0, -1], ->(value) { [0, 0, 5, 5, { line_width: value }] }],
      [:ellipse, "ellipse dimensions must be positive", [1], [0, -1], ->(value) { [0, 0, value, 5] }],
      [:ellipse, "ellipse dimensions must be positive", [1], [0, -1], ->(value) { [0, 0, 5, value] }],
      [:ellipse, "ellipse line width must be positive", [1], [0, -1], ->(value) { [0, 0, 5, 5, { line_width: value }] }],
      [:arrow, "arrow width must be positive", [1], [0, -1], ->(value) { [0, 0, 5, 5, { width: value }] }],
      [:arrow, "arrow head length must be non-negative and finite", [0], [-0.1, infinite, unknown], ->(value) { [0, 0, 5, 5, { head: value }] }],
      [:round, "corner radius must be positive", [1], [0, -1], ->(value) { [value] }],
      [:background, "the angle must be finite", [-720, 0], [infinite, unknown], ->(value) { ["#000000", "#ffffff", { angle: value }] }],
      [:text, "font size must be positive", [1], [0, -1], ->(value) { ["a", { size: value }] }],
      [:text, "text padding must not be negative", [0], [-1], ->(value) { ["a", { padding: value }] }],
      [:text, "outline width must be positive", [1], [0, -1], ->(value) { ["a", { outline: "#000000", outline_width: value }] }],
      [:text, "text width must be positive", [1], [0, -1], ->(value) { ["a", { width: value }] }],
      [:text, "text height must be positive", [1], [0, -1], ->(value) { ["a", { vertical: true, height: value }] }],
      [:badge, "badge size must be at least 8", [8], [7, -1], ->(value) { [1, 5, 5, { size: value }] }],
      [:append, "gap must not be negative", [0], [-1], ->(value) { [{ gap: value }] }],
      [:montage, "gap must not be negative", [0], [-1], ->(value) { [{ gap: value }] }],
      [:montage, "columns must be positive", [1], [0, -1], ->(value) { [{ columns: value }] }],
      [:spritesheet, "gap must not be negative", [0], [-1], ->(value) { [{ gap: value }] }],
      [:spritesheet, "max_width must be positive", [12], [0, -1], ->(value) { [{ max_width: value }] }],
      [:spritesheet, "an image is wider than max_width", [12], [11], ->(value) { [{ max_width: value }] }],
      [:diff, "threshold must be between 0 and 255", [0, 255], [-0.1, 255.1, infinite, unknown], ->(value) { [opaque, { threshold: value }] }]
    ].each do |name, message, good, bad, arguments|
      # The sheets of several images take a list.
      first = %i[append montage spritesheet].include?(name) ? [image] : image
      run = lambda do |value|
        list = arguments.call(value)
        options = list.last.is_a?(Hash) ? list.pop : {}
        Retouch::Operations.public_send(name, first, *list, **options)
      end
      good.each { |value| assert_nothing_raised("#{name} #{value}") { run.call(value) } }
      bad.each { |value| assert_equal message, assert_raise(ArgumentError, "#{name} #{value.inspect}") { run.call(value) }.message, "#{name} #{value.inspect}" }
    end
  end

  test "operations say what they take besides numbers" do
    {
      -> { Retouch::Operations.append([small], direction: :diagonal) } => [ArgumentError, "direction must be vertical or horizontal"],
      -> { Retouch::Operations.append([]) } => [ArgumentError, "at least one image is required"],
      -> { Retouch::Operations.spritesheet([]) } => [ArgumentError, "at least one image is required"],
      -> { Retouch::Operations.montage([small, 1]) } => [TypeError, "images must contain only Tessel::Image values"],
      -> { Retouch::Operations.append([small, Tessel::Image.new(0, 2)]) } => [ArgumentError, "images must have positive dimensions"],
      -> { Retouch::Operations.append([small, Tessel::Image.new(2, 0)]) } => [ArgumentError, "images must have positive dimensions"],
      -> { Retouch::Operations.diff(small, 1) } => [TypeError, "expected and actual must be Tessel::Image values"],
      -> { Retouch::Operations.diff(1, small) } => [TypeError, "expected and actual must be Tessel::Image values"],
      -> { Retouch::Operations.diff(small, Tessel::Image.new(4, 2)) } => [ArgumentError, "images must have the same dimensions"],
      -> { Retouch::Operations.diff(small, Tessel::Image.new(5, 3)) } => [ArgumentError, "images must have the same dimensions"],
      -> { Retouch::Operations.apply(1, :flip) } => [TypeError, "image must be a Tessel::Image"],
      -> { Retouch::Operations.apply(small, :flup) } => [ArgumentError, "unknown operation: flup (did you mean flop?)"],
      -> { Retouch::Operations.text(small, "a", width: 9, align: :top) } => [ArgumentError, "text align must be left, center, right, or justify"],
      -> { Retouch::Pipeline.new(1) } => [TypeError, "image must be a Tessel::Image"],
      -> { Retouch::ImageIO.write(1, "a.png") } => [TypeError, "image must be a Tessel::Image"],
      -> { Retouch::Geometry.parse("x") } => [ArgumentError, "geometry needs at least one dimension"],
      -> { Retouch::Geometry.parse("0%") } => [ArgumentError, "geometry dimensions must be positive"]
    }.each do |action, (error, message)|
      assert_equal message, assert_raise(error, message, &action).message
    end
  end

  test "operations leave images without pixels as they are" do
    [[0, 3], [3, 0], [0, 0]].each do |width, height|
      empty = Tessel::Image.new(width, height)
      { blur: [1], sharpen: [1], pixelate: [2], normalmap: [], invert: [], grayscale: [], flip: [], flop: [] }.each do |name, arguments|
        result = Retouch::Operations.public_send(name, empty, *arguments)
        assert_equal [width, height], [result.width, result.height], name.to_s
        assert_not_same empty, result
      end
      assert_equal [0, 0, 0.0], Retouch::Operations.diff(empty, empty).values_at(:pixels, :total, :rate)
    end
  end

  test "geometry keeps every size between one and a million pixels" do
    size = ->(geometry, *source) { Retouch::Geometry.parse(geometry).target_size(*source) }
    assert_equal [1_000_000, 1], size.call("1000000x1!", 5, 5)
    assert_equal [1_000_000] * 2, size.call("2000000x2000000!", 5, 5)
    assert_equal [1_000_000] * 2, size.call("2000000", 5, 5)
    assert_equal [1, 1], size.call("1%", 5, 5)
    assert_equal [1, 1], size.call("1%x1%", 5, 5)
    assert_equal([[20, 10], [10, 5]], ["50%x", "x25%"].map { |geometry| size.call(geometry, 40, 20) })
    assert_equal [100, 1], size.call("100", 1000, 3)
    assert_equal [1, 100], size.call("x100", 3, 1000)
    # A share of one side and a number for the other one.
    assert_equal [200, 30], size.call("50%x30!", 400, 200)
    assert_equal [60, 30], size.call("50%x30", 400, 200)
    assert_equal [200, 100], size.call("300x50%", 400, 200)
    geometry = Retouch::Geometry.parse("20x10")
    assert_equal [0, 0, :fit], [geometry.offset_x, geometry.offset_y, geometry.mode]
  end
end
