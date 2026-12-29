# frozen_string_literal: true

require_relative "test_helper"

class GlyphicIntegrationTest < Test::Unit::TestCase
  test "Glyphic renders text with a background band without changing the source" do
    begin
      require "glyphic"
    rescue LoadError
      omit "optional glyphic gem is not installed"
    end

    source = Tessel::Image.new(40, 24)
    result = Retouch::Operations.text(source, "A", x: 8, y: 8, size: 16, color: "#ffffff", background: "#18202ddd", padding: 2)

    assert_equal [0, 0, 0, 0], source[6, 6]
    assert_equal [24, 32, 45, 221], result[6, 6]
    assert_operator result.bytes.bytes.each_slice(4).count { |red, green, blue, alpha| red == 255 && green == 255 && blue == 255 && alpha == 255 }, :>, 0
  end

  test "the command draws text in any script without a locale" do
    root = File.expand_path("..", __dir__)
    Dir.mktmpdir do |directory|
      input, output = %w[写真.png 出力.png].map { |name| File.join(directory, name) }
      Tessel::Image.new(40, 20).write(input)
      command = [RbConfig.ruby, *$LOAD_PATH.map { |path| "-I#{path}" }, File.join(root, "exe", "retouch"), input, "text", "売上", "-o", output]
      errors, status = Open3.capture2e({ "LC_ALL" => "C" }, *command)

      assert_equal [true, true], [status.success?, File.exist?(output)], errors
      assert_match(/no letter shapes for 売 上;/, errors.dup.force_encoding("UTF-8"))
    end
  end

  test "justified text reaches the right edge of its width" do
    require "glyphic"
    omit "glyphic >= 0.8.0 is required" unless Glyphic::Layout.respond_to?(:stretch)

    right = lambda do |align|
      image = Retouch::Operations.text(Tessel::Image.new(100, 40), "HH HH HH HH", x: 0, y: 0, width: 60, align:)
      (0...image.width).select { |x| (0...12).any? { |y| image[x, y].last.positive? } }.max
    end
    assert_operator right.call(:left), :<, 57
    assert_operator right.call(:justify), :>=, 57
  end

  test "an aligned line has the same outline as a plain one" do
    require "glyphic"
    omit "glyphic >= 0.2.0 is required" if Gem::Version.new(Glyphic::VERSION) < Gem::Version.new("0.2.0")

    draw = ->(**options) { Retouch::Operations.text(Tessel::Image.new(80, 40), "HxM", at: :center, outline: "#ff0000", outline_width: 4, **options).bytes }
    %i[left center right].each { |align| assert_equal draw.call, draw.call(align:), align.to_s }
  end

  test "text wraps to a width and aligns its lines with its position" do
    require "glyphic"
    omit "glyphic >= 0.2.0 is required" if Gem::Version.new(Glyphic::VERSION) < Gem::Version.new("0.2.0")

    source = Tessel::Image.new(200, 100)
    draw = ->(**options) { Retouch::Operations.text(source, "HHHH HH", size: 18, **options) }
    assert_equal 1, line_edges(draw.call(at: :west)).length

    west, center, east = %i[west center east].map { |at| line_edges(draw.call(at:, width: 60)) }
    assert_equal [2, 2, 2], [west, center, east].map(&:length)
    assert_equal west[0][0], west[1][0]
    assert_operator center[0][0], :<, center[1][0]
    assert_operator center[0][1], :>, center[1][1]
    assert_equal east[0][1], east[1][1]
    assert_operator east[0][0], :<, east[1][0]

    assert_equal draw.call(at: :center, width: 60, align: "left").crop(70, 0, 60, 100).bytes, draw.call(x: 70, y: 32, width: 60).crop(70, 0, 60, 100).bytes
    assert_equal draw.call(at: :west).bytes, draw.call(at: :west, align: :center).bytes
    assert_equal draw.call(at: :west, width: 60).bytes, run_text("--at", "west", "--width", "60", source).bytes
    assert_raise(ArgumentError) { draw.call(width: 0) }
    assert_raise(ArgumentError) { draw.call(align: :top) }
  end

  test "text has an outline around the letters, which stay in place" do
    require "glyphic"
    omit "glyphic >= 0.2.0 is required" if Gem::Version.new(Glyphic::VERSION) < Gem::Version.new("0.2.0")

    source = Tessel::Image.new(120, 60)
    draw = ->(**options) { Retouch::Operations.text(source, "HHHH HH", size: 18, color: "#fff", **options) }
    pixels = ->(image, color) { image.bytes.unpack("N*").each_index.select { |index| image.bytes.unpack1("N", offset: index * 4) == color } }
    [{ x: 20, y: 20 }, { x: 20, y: 10, width: 60 }].each do |place|
      outlined = draw.call(**place, outline: "#ff0000")
      assert_equal pixels.call(draw.call(**place), 0xffffffff), pixels.call(outlined, 0xffffffff)
      assert_operator pixels.call(outlined, 0xff0000ff).length, :>, 50
    end
    # The outline stays inside of the image, too.
    assert_equal 0, line_edges(draw.call(at: :south_west, padding: 0, outline: "#ff0000")).first.first
    assert_operator pixels.call(draw.call(x: 20, y: 20, outline: "#f00", outline_width: 4), 0xff0000ff).length, :>, pixels.call(draw.call(x: 20, y: 20, outline: "#f00"), 0xff0000ff).length

    assert_equal draw.call(at: :center, outline: "#f00", outline_width: 2).bytes, run_text("--at", "center", "--outline", "#f00", "--outline-width", "2", source).bytes
    assert_raise(ArgumentError) { draw.call(outline: "#f00", outline_width: 0) }
    assert_raise(ArgumentError) { draw.call(outline_width: 2) }
  end

  test "vertical text runs from top to bottom and breaks at its height" do
    require "glyphic"
    omit "needs glyphic 0.8.0" unless Glyphic.default.respond_to?(:render_vertical)

    source = Tessel::Image.new(120, 120)
    draw = ->(**options) { Retouch::Operations.text(source, "HHHH HH", vertical: true, size: 18, color: "#fff", **options) }
    size = ->(image) { Retouch::Operations.trim(image).then { |box| [box.width, box.height] } }
    whole, broken = [draw.call(x: 5, y: 5), draw.call(x: 5, y: 5, height: 60)].map { |image| size.call(image) }
    assert_operator whole[1], :>, whole[0] * 3
    assert_operator broken[1], :<=, 60
    assert_operator broken[0], :>, whole[0]
    assert_equal draw.call(at: :east, height: 40, outline: "#f00").bytes, run_text("--at", "east", "--vertical", "--height", "40", "--outline", "#f00", source).bytes
    assert_raise(ArgumentError) { draw.call(width: 40) }
    assert_raise(ArgumentError) { draw.call(height: 0) }
    assert_raise(ArgumentError) { Retouch::Operations.text(source, "H", height: 40) }
  end

  test "text in a font file has smooth edges unless antialias is off" do
    require "glyphic"
    omit "glyphic >= 0.2.0 is required" if Gem::Version.new(Glyphic::VERSION) < Gem::Version.new("0.2.0")
    font = ["/System/Library/Fonts/Supplemental/Arial.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"].find { |path| File.file?(path) }
    omit "no known font is installed" unless font

    source = Tessel::Image.new(60, 40)
    smooth, sharp = [true, false].map { |antialias| Retouch::Operations.text(source, "Sg", x: 8, y: 8, size: 24, font:, antialias:) }
    levels = ->(image) { image.bytes.unpack("x3C" * (60 * 40)).uniq.length }
    assert_operator levels.call(smooth), :>, 2
    assert_equal 2, levels.call(sharp)
    assert_equal smooth.bytes, Retouch::Operations.text(source, "Sg", x: 8, y: 8, size: 24, font:).bytes
    Dir.mktmpdir do |directory|
      input, output = %w[in.png out.png].map { |name| File.join(directory, name) }
      source.write(input)
      [[[], smooth], [%w[--no-antialias], sharp]].each do |options, expected|
        assert_equal 0, Retouch::CLI.run([input, "text", "Sg", "--x", "8", "--y", "8", "--size", "24", "--font", font, *options, "-o", output, "--force"], out: StringIO.new)
        assert_equal expected.bytes, Tessel.read(output).bytes
      end
    end
  end

  test "the command takes each character from the first font that has it" do
    require "glyphic"
    omit "needs glyphic 0.8.0" unless Glyphic.respond_to?(:system_fonts)

    Dir.mktmpdir do |directory|
      fonts = { "A" => 3, "B" => 5 }.map do |character, width|
        path = File.join(directory, "#{character}.bdf")
        row = format("%02X", (0xff << (8 - width)) & 0xff)
        File.write(path, <<~BDF)
          STARTFONT 2.1
          FONTBOUNDINGBOX 8 4 0 0
          STARTPROPERTIES 2
          FONT_ASCENT 4
          FONT_DESCENT 0
          ENDPROPERTIES
          CHARS 1
          STARTCHAR #{character}
          ENCODING #{character.ord}
          DWIDTH 8 0
          BBX #{width} 1 0 0
          BITMAP
          #{row}
          ENDCHAR
          ENDFONT
        BDF
        path
      end
      input, output = %w[in.png out.png].map { |name| File.join(directory, name) }
      Tessel::Image.new(24, 8).write(input)
      assert_equal 0, Retouch::CLI.run([input, "text", "AB", "--font", fonts[0], "--font", fonts[1], "-o", output], out: StringIO.new)
      image = Tessel.read(output)
      columns = (0...24).select { |x| image[x, 3][3].positive? }
      assert_equal [0, 1, 2, 8, 9, 10, 11, 12], columns
    end
  end

  private

  # The first and last column of each line of text.
  def line_edges(image)
    rows = Array.new(image.height) { |y| (0...image.width).select { |x| image[x, y][3].positive? } }
    rows.chunk_while { |above, below| above.empty? == below.empty? }.reject { |line| line.first.empty? }.map { |line| line.flatten.minmax }
  end

  def run_text(*options, source)
    Dir.mktmpdir do |directory|
      input, output = %w[in.png out.png].map { |name| File.join(directory, name) }
      source.write(input)
      assert_equal 0, Retouch::CLI.run([input, "text", "HHHH HH", "--size", "18", *options, "-o", output], out: StringIO.new)
      Tessel.read(output)
    end
  end
end
