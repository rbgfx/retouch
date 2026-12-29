# frozen_string_literal: true

require_relative "test_helper"

class RetouchTest < Test::Unit::TestCase
  test "objects with to_image stand for images" do
    image = Tessel::Image.new(4, 2, fill: "#ff0000")
    chart = Struct.new(:to_image).new(image)
    assert_equal image.bytes, Retouch.open(chart).to_image.bytes
    assert_equal image.bytes, Retouch.open(image).to_image.bytes
    assert_equal image.bytes, Retouch.from_image(chart).to_image.bytes
    small = Retouch.open(chart, thumbnail: "2x").to_image
    assert_equal [2, 1], [small.width, small.height]
    assert_equal image.bytes, Retouch::Pipeline.new(Tessel::Image.new(4, 2)).overlay(chart).to_image.bytes
    assert_equal Retouch.montage([image, image]).to_image.bytes, Retouch.montage([chart, Retouch.open(chart)]).to_image.bytes
    assert_equal Retouch.append([image, image]).to_image.bytes, Retouch.append([chart, image], jobs: 2).to_image.bytes
  end

  test "geometry handles fit, stretch, cover, percentages, shrink, and offsets" do
    assert_equal [800, 600], Retouch::Geometry.parse("800x600!").target_size(400, 300)
    assert_equal [200, 150], Retouch::Geometry.parse("50%").target_size(400, 300)
    assert_equal [800, 600], Retouch::Geometry.parse("800x").target_size(400, 300)
    assert_equal [400, 300], Retouch::Geometry.parse("800x600>").target_size(400, 300)
    assert_equal [800, 600], Retouch::Geometry.parse("800x600").target_size(400, 300)
    assert_equal [4, 2], Retouch::Geometry.parse("2x2^").target_size(4, 2)
    assert_equal [800, 600], Retouch::Geometry.parse("x600").target_size(400, 300)
    assert_equal [200, 50], Retouch::Geometry.parse("50%x25%").target_size(400, 200)
    assert_equal [800, 600], Retouch::Geometry.parse("800").target_size(400, 300)
    assert_equal [400, 300], Retouch::Geometry.parse("800>").target_size(400, 300)
    geometry = Retouch::Geometry.parse("20x10-3+4")
    assert_equal [-3, 4], [geometry.offset_x, geometry.offset_y]
    assert_raise(ArgumentError) { Retouch::Geometry.parse("0x20") }
    assert_raise(ArgumentError) { Retouch::Geometry.parse("garbage") }
    assert_raise(ArgumentError) { Retouch::Geometry.parse("20x10+2") }
  end

  test "gravity covers all nine anchors and rejects unknown positions" do
    expected = {
      north_west: [0, 0], north: [40, 0], north_east: [80, 0],
      west: [0, 35], center: [40, 35], east: [80, 35],
      south_west: [0, 70], south: [40, 70], south_east: [80, 70]
    }
    expected.each { |gravity, offset| assert_equal offset, Retouch::Gravity.offset(100, 80, 20, 10, gravity) }
    assert_equal [0, 0], Retouch::Gravity.offset(100, 80, 20, 10, "north-west")
    assert_raise(ArgumentError) { Retouch::Gravity.offset(10, 10, 1, 1, :middle) }
  end

  test "icons hold the image in each size that is not larger" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "logo.ico")
      icons = lambda do |width, height|
        Retouch.from_image(Tessel::Image.new(width, height, fill: "#c04080")).save(path)
        bytes = File.binread(path)
        reserved, type, count = bytes.unpack("v3")
        assert_equal [0, 1], [reserved, type]
        Array.new(count) do |index|
          side, height, colors, empty, planes, bits, length, offset = bytes.unpack("@#{6 + (16 * index)}C4v2V2")
          assert_equal [side, 0, 0, 1, 32], [height, colors, empty, planes, bits]
          image = Tessel::PNG.decode(bytes.byteslice(offset, length))
          assert_equal [side.zero? ? 256 : side] * 2, [image.width, image.height]
          image
        end
      end

      assert_equal [16, 32, 48, 256], icons.call(300, 150).map(&:width)
      assert_equal [16, 32, 48], icons.call(100, 255).map(&:width)
      assert_equal [16, 32, 48, 256], icons.call(100, 256).map(&:width)
      small, = icons.call(12, 6)
      assert_equal [[0, 0, 0, 0], [192, 64, 128, 255], [0, 0, 0, 0]], [small[5, 2], small[5, 3], small[5, 9]]
    end
  end

  test "JPEG files are read and written with a quality" do
    omit "tessel with JPEG is required" unless defined?(Tessel::JPEG)

    Dir.mktmpdir do |directory|
      small, large = %w[small.jpg large.jpeg].map { |name| File.join(directory, name) }
      Retouch.from_image(Tessel::Image.new(40, 20, fill: "#c04080")).text("AB", size: 8).save(large)
      assert_equal 0, Retouch::CLI.run([large, "resize", "50%", "--quality", "40", "-o", small], out: StringIO.new, err: StringIO.new)

      image = Retouch.open(small).to_image
      assert_equal [20, 10, "JPEG"], [image.width, image.height, image.metadata["format"]]
      assert_operator File.size(small), :<, File.size(large)
      assert_equal 2, Retouch::CLI.run([large, "flip", "--quality", "0", "-o", small, "--force"], out: StringIO.new, err: StringIO.new)
    end
  end

  test "photos are read upright and keep their color profile" do
    omit "tessel with color profiles is required" unless Tessel::Image.method_defined?(:upright)

    Dir.mktmpdir do |directory|
      path = File.join(directory, "photo.png")
      profile = "#{"\0" * 16}RGB #{"\1" * 40}".b
      exif = "MM\0*".b + [8, 1, 0x112, 3, 1, 6, 0].pack("Nn3Nn2")
      chunk = "".b
      Tessel::PNG::Chunk.write(chunk, "eXIf", exif)
      png = Tessel::PNG.encode(Tessel::Image.new(4, 2, fill: "#123456"), icc_profile: profile)
      File.binwrite(path, png.byteslice(0, 33) + chunk + png.byteslice(33..))

      saved = Tessel.read(Retouch.open(path).resize("200%").grayscale.save(File.join(directory, "saved.png"), optimize: true))
      assert_equal [4, 8, 1, profile], [saved.width, saved.height, saved.orientation, saved.icc_profile]
      stripped = Tessel.read(Retouch.open(path).save(File.join(directory, "stripped.png"), strip: true))
      assert_equal [2, 4, nil], [stripped.width, stripped.height, stripped.icc_profile]
      [[], %w[--strip]].zip([profile, nil]) do |options, kept|
        assert_equal 0, Retouch::CLI.run([path, "-o", File.join(directory, "command.png"), "--force", *options], out: StringIO.new)
        assert_equal [kept], [Tessel.read(File.join(directory, "command.png")).icc_profile]
      end
    end
  end

  test "pipelines are lazy and do not mutate their source" do
    image = sample_image
    result = Retouch.from_image(image).flop.resize("4x4!", filter: :nearest).to_image
    assert_equal [255, 0, 0, 255], image[0, 0]
    assert_equal [4, 4], [result.width, result.height]
    assert_instance_of Retouch::Pipeline, Retouch.from_image(image)
    assert_equal image.bytes, Retouch.from_image(image).to_image.bytes
  end

  test "resize filters preserve dimensions and transparent edge colors" do
    image = sample_image
    %i[nearest bilinear bicubic lanczos3].each do |filter|
      result = Retouch.from_image(image).resize("4x4!", filter:).to_image
      assert_equal [4, 4], [result.width, result.height]
      assert_operator result[3, 3][3], :<, 255
    end
    assert_raise(ArgumentError) { Retouch.from_image(image).resize("3x3!", filter: :unknown).to_image }
    transparent_red = Tessel::Image.new(2, 1)
    transparent_red[0, 0] = [255, 0, 0, 0]
    transparent_red[1, 0] = [0, 0, 255, 255]
    pixel = Retouch.from_image(transparent_red).resize("4x1!", filter: :bilinear).to_image[1, 0]
    assert_operator pixel[0], :<, 20
    assert_operator pixel[2], :>, 240

    checker = Tessel::Image.new(2, 2)
    checker[0, 0] = [0, 0, 0, 255]
    checker[1, 0] = [255, 255, 255, 255]
    checker[0, 1] = [255, 255, 255, 255]
    checker[1, 1] = [0, 0, 0, 255]
    average = Retouch.from_image(checker).resize("1x1", filter: :bilinear).to_image[0, 0]
    assert_equal [128, 128, 128, 255], average

    gradient = Tessel::Image.new(4, 1)
    [0, 64, 128, 192].each_with_index { |value, x| gradient[x, 0] = [value, value, value, 255] }
    downscaled_gradient = Retouch::Operations.resize(gradient, "2x1!", filter: :bilinear)
    assert_equal [40, 40, 40, 255], downscaled_gradient[0, 0]
    assert_equal [152, 152, 152, 255], downscaled_gradient[1, 0]
  end

  test "resampling uses normalized fixed-point weights and preserves RGBA output" do
    scale = Retouch::Operations::WEIGHT_SCALE
    %i[bilinear bicubic lanczos3].each do |filter|
      [[13, 5], [5, 13]].each do |source, target|
        weights = Retouch::Operations.send(:axis_weights, source, target, filter)
        weights.each do |taps|
          assert_equal scale, taps.sum(&:last)
          assert(taps.all? { |_, weight| weight.is_a?(Integer) })
        end
      end
    end

    image = Tessel::Image.new(3, 2)
    [[255, 10, 0, 255], [0, 255, 10, 192], [20, 40, 255, 64],
     [255, 0, 255, 0], [0, 0, 0, 128], [250, 220, 30, 255]].each_with_index do |pixel, i|
      image[i % 3, i / 3] = pixel
    end
    points = [[0, 0], [1, 1], [2, 1], [3, 2]]
    reference = {
      bilinear: [[255, 10, 0, 255], [83, 107, 4, 148], [77, 165, 32, 160], [250, 220, 30, 255]],
      bicubic: [[255, 1, 0, 255], [75, 122, 1, 149], [68, 172, 30, 162], [255, 244, 29, 255]],
      lanczos3: [[255, 0, 1, 255], [76, 128, 0, 149], [68, 176, 30, 164], [255, 253, 29, 255]]
    }
    reference.each do |filter, expected_pixels|
      output = Retouch::Operations.resize(image, "4x3!", filter:)
      actual_pixels = points.map { |x, y| output[x, y] }
      actual_pixels.zip(expected_pixels).each do |actual, expected|
        error = actual.zip(expected).map { |value, reference_value| (value - reference_value).abs }.max
        assert_operator error, :<=, 1, "#{filter} changed RGBA pixel by more than one level"
      end
    end

    gradient = Tessel::Image.new(13, 9)
    9.times do |y|
      13.times do |x|
        gradient[x, y] = [((47 * x) + (19 * y) + (13 * x * y)) % 256, ((31 * x) + (83 * y) + (7 * x * y)) % 256,
                          ((71 * x) + (37 * y) + (17 * x * y)) % 256, ((73 * x) + (101 * y) + (11 * x * y)) % 256]
      end
    end
    lanczos = Retouch::Operations.resize(gradient, "19x14!", filter: :lanczos3)
    assert_equal [5, 160, 167, 78], lanczos[14, 4]
  end

  test "blur weighs the neighbors of opaque and translucent pixels" do
    blur_lines = lambda do |lines|
      lines.map do |line|
        line.each_index.map do |position|
          near = (-3..3).map { |offset| [line[(position + offset).clamp(0, line.length - 1)], Math.exp(-(offset**2) / (2 * 0.8 * 0.8))] }
          alpha = near.sum { |pixel, weight| pixel[3] * weight }
          color = Array.new(3) { |channel| (near.sum { |pixel, weight| pixel[channel] * pixel[3] * weight } / alpha).round }
          [*color, (alpha / near.sum(&:last)).round]
        end
      end
    end
    random = Random.new(1)
    [[7, 5, 255, [255]], [6, 5, 9, [255]], [7, 5, 255, [*1..255]], [7, 9, 255, [255, 255, 255, 40]]].each do |width, height, brightest, alphas|
      rows = Array.new(height) { |y| Array.new(width) { [*Array.new(3) { random.rand(0..brightest) }, alphas.length < 5 ? alphas[y % alphas.length] : alphas.sample(random:)] } }
      image = Tessel::Image.from_rgba(width, height, rows.flatten.pack("C*"))
      expected = blur_lines.call(blur_lines.call(rows).transpose).transpose
      assert_equal expected.flatten, Retouch::Operations.blur(image, 0.8).bytes.bytes
    end
  end

  test "resize filters clamp overshoot on opaque images" do
    image = Tessel::Image.new(6, 2, fill: "#000000")
    image.fill_rect(3, 0, 3, 2, "#ffffff")
    { bicubic: [0, 0, 0, 0, 0, 5, 128, 250, 255, 255, 255, 255, 255], lanczos3: [0, 1, 8, 0, 0, 6, 128, 249, 255, 255, 247, 254, 255] }.each do |filter, expected|
      assert_equal expected.flat_map { |value| [value, value, value, 255] } * 2, Retouch::Operations.resize(image, "13x2!", filter:).bytes.bytes
    end
  end

  test "shape operations preserve orientation, metadata, and padding" do
    image = sample_image
    assert_equal image[0, 0], Retouch::Operations.rotate(image, 90)[1, 0]
    assert_equal image[0, 0], Retouch::Operations.rotate(image, 180)[1, 1]
    rotated = Retouch::Operations.rotate(image, 30)
    assert_equal [3, 3], [rotated.width, rotated.height]
    center_pixel = Tessel::Image.new(3, 3)
    center_pixel[1, 1] = [255, 0, 0, 255]
    rotated_center = Retouch::Operations.rotate(center_pixel, 30)
    assert_equal [255, 0, 0, 255], rotated_center[2, 2]
    assert_equal image[1, 0], Retouch::Operations.flop(image)[0, 0]
    assert_equal image[0, 1], Retouch::Operations.flip(image)[0, 0]
    assert_equal image[1, 1], Retouch::Operations.crop(image, "1x1+1+1")[0, 0]
    assert_equal [4, 4], [Retouch::Operations.pad(image, 1).width, Retouch::Operations.pad(image, 1).height]
    assert_equal [4, 3], [Retouch::Operations.extend(image, 4, 3, gravity: :south_east).width, Retouch::Operations.extend(image, 4, 3).height]
    assert_equal [4, 4], [Retouch::Operations.border(image, 1).width, Retouch::Operations.border(image, 1).height]
    trim = Tessel::Image.new(3, 3, fill: "#ff0000")
    trim[1, 1] = [0, 0, 255, 255]
    assert_equal [1, 1], [Retouch::Operations.trim(trim).width, Retouch::Operations.trim(trim).height]
    fuzzy_trim = Tessel::Image.new(3, 1, fill: [10, 10, 10, 255])
    fuzzy_trim[1, 0] = [20, 20, 20, 255]
    fuzzy_trim[2, 0] = [11, 10, 10, 255]
    assert_equal [1, 1], [Retouch::Operations.trim(fuzzy_trim, fuzz: 1).width, Retouch::Operations.trim(fuzzy_trim, fuzz: 1).height]
    assert_raise(ArgumentError) { Retouch::Operations.pad(image, -1) }
    assert_raise(ArgumentError) { Retouch::Operations.extend(image, 1, 1) }
  end

  test "Tessel formats round-trip and info reports the format" do
    Dir.mktmpdir do |dir|
      %w[png ppm bmp].each do |extension|
        path = File.join(dir, "pixel.#{extension}")
        sample_image.write(path)
        loaded = Retouch.open(path)
        assert_equal sample_image[0, 0], loaded.to_image[0, 0]
        assert_equal(extension == "ppm" ? "PPM" : extension.upcase, loaded.info[:format])
      end
      stripped = File.join(dir, "stripped.png")
      image = Retouch.open(File.join(dir, "pixel.png"))
      assert_empty image.thumbnail("1x").to_image.metadata
      image.thumbnail("1x").save(stripped)
      assert_equal "PNG", Retouch.open(stripped).info[:format]
    end
  end

  test "CLI names a missing file" do
    err = StringIO.new
    assert_equal 1, Retouch::CLI.run(%w[info missing.png], out: StringIO.new, err:)
    assert_equal "retouch: No such file or directory - missing.png\n", err.string
  end

  test "CLI reads the standard input and writes a PNG to the standard output" do
    png = Tessel::PNG.encode(sample_image)
    run = lambda do |*arguments, data|
      out = StringIO.new
      err = StringIO.new
      status = Retouch::CLI.run(arguments, out:, err:, input: StringIO.new(data))
      [status, out.string.b, err.string]
    end

    status, bytes, = run.call("-", "resize", "4x4!", "-o", "-", png)
    assert_equal [0, 4, 4], [status, Tessel::PNG.decode(bytes).width, Tessel::PNG.decode(bytes).height]
    Dir.mktmpdir do |dir|
      file = File.join(dir, "file.png")
      assert_equal [0, "#{file}\n", ""], run.call("-", "flip", "-o", file, png)
      status, bytes, = run.call(file, "-", "append", "-o", "-", png)
      assert_equal [0, sample_image.height * 2], [status, Tessel::PNG.decode(bytes).height]
    end
    status, bytes, message = run.call("-", "flip", "-o", "-", "no image")
    assert_equal [1, ""], [status, bytes]
    assert_match(/unsupported image format for the standard input/, message)
  end

  test "CLI transforms one image, reports info, and validates output rules" do
    Dir.mktmpdir do |dir|
      input = File.join(dir, "input.png")
      sample_image.write(input)
      output = File.join(dir, "nested", "small.png")
      out = StringIO.new
      err = StringIO.new

      assert_equal 0, Retouch::CLI.run([input, "resize", "4x4!", "--filter", "nearest", "-o", output], out:, err:)
      assert_equal 4, Tessel.read(output).width
      assert_equal 1, Retouch::CLI.run([input, "invert", "-o", output], out:, err:)
      assert_equal 4, Tessel.read(output).width
      quiet = StringIO.new
      assert_equal 0, Retouch::CLI.run([input, "invert", "-o", output, "--force", "--quiet"], out: quiet, err:)
      assert_empty quiet.string
      assert_equal 0, Retouch::CLI.run([input, "resize", "1x", "-o", File.join(dir, "dry.png"), "--dry-run"], out:, err:)
      assert_false File.exist?(File.join(dir, "dry.png"))
      verbose = StringIO.new
      assert_equal 0, Retouch::CLI.run([input, "grayscale", "-o", File.join(dir, "verbose.png"), "--verbose"], out: verbose, err:)
      assert_match(/^grayscale \d+\.\d{3}s$/, verbose.string)
      info = StringIO.new
      assert_equal 0, Retouch::CLI.run(["info", input], out: info, err:)
      assert_equal "PNG", JSON.parse(info.string).fetch("format")
      copy = File.join(dir, "infos", "copy.png")
      FileUtils.mkdir_p(File.dirname(copy))
      FileUtils.cp(input, copy)
      { [input, copy] => [input, copy], [File.dirname(copy)] => [copy], [File.join(dir, "infos", "*.png")] => [copy], ["-", copy] => ["-", copy], ["-"] => "-" }.each do |inputs, paths|
        infos = StringIO.new
        assert_equal 0, Retouch::CLI.run(["info", *inputs], out: infos, err:, input: StringIO.new(File.binread(input)))
        images = JSON.parse(infos.string)
        assert_equal paths, images.is_a?(Array) ? images.map { |image| image.fetch("path") } : images.fetch("path")
      end
      [%w[info], ["info", File.join(dir, "infos", "*.gif")]].each do |arguments|
        assert_equal 2, Retouch::CLI.run(arguments, out: StringIO.new, err: StringIO.new)
      end
      help = StringIO.new
      assert_equal 0, Retouch::CLI.run(["--help"], out: help, err:)
      assert_include help.string, "Usage: retouch INPUT"
      assert_equal 0, Retouch::CLI.run(%w[help resize], out:, err:)
      assert_include out.string, "resize GEOMETRY"
      assert_equal 2, Retouch::CLI.run([input, "unknown", "1x", "-o", output], out:, err:)
      assert_equal 2, Retouch::CLI.run([input, "resize", "1x"], out:, err:)
      assert_equal 2, Retouch::CLI.run([input, File.join(dir, "other.png"), "resize", "1x", "-o", output], out:, err:)
    end
  end

  test "palette returns the main colors of an image, not mixtures" do
    image = Tessel::Image.new(200, 160, fill: "#f4f1ea")
    image.fill_rect(0, 0, 200, 40, "#1e3a5f")
    image.fill_rect(0, 80, 80, 40, "#e07a5f")
    image.fill_rect(120, 80, 20, 40, "#81b29a")
    picture = Retouch.open(image)
    colors = ->(palette) { palette.map { |entry| entry[:color] } }
    assert_equal [["#f4f1ea", 0.625], ["#1e3a5f", 0.25], ["#e07a5f", 0.1], ["#81b29a", 0.025]], picture.palette.map(&:values)
    assert_equal %w[#f4f1ea #1e3a5f #e07a5f], colors.call(picture.palette(colors: 3))
    assert_equal ["#f4f1ea"], colors.call(picture.palette(colors: 1))

    clear = Tessel::Image.new(4, 4)
    assert_equal [], Retouch.open(clear).palette
    clear.fill_rect(0, 0, 1, 1, "#ff0000")
    assert_equal [{ color: "#ff0000", share: 1.0 }], Retouch.open(clear).palette
    assert_raise(ArgumentError) { picture.palette(colors: 0) }

    Dir.mktmpdir do |dir|
      image.write(File.join(dir, "page.png"))
      out = StringIO.new
      assert_equal 0, Retouch::CLI.run(["info", File.join(dir, "page.png"), "--palette", "2"], out:, err: StringIO.new)
      assert_equal %w[#f4f1ea #1e3a5f], colors.call(JSON.parse(out.string, symbolize_names: true).fetch(:palette))
    end
  end

  test "CLI names misspelled operations and unusable output formats before processing" do
    Dir.mktmpdir do |dir|
      input = File.join(dir, "input.png")
      sample_image.write(input)
      run = lambda do |*arguments|
        out = StringIO.new
        err = StringIO.new
        [Retouch::CLI.run(arguments, out:, err:), out.string, err.string]
      end

      [[input, "blurr", "3"], [input, "blurr", "3", "flip"]].each do |arguments|
        status, _out, err = run.call(*arguments, "-o", File.join(dir, "x.png"))
        assert_equal 2, status
        assert_include err, "unknown operation: blurr (did you mean blur?)"
      end
      status, _out, err = run.call(input)
      assert_equal [2, true], [status, err.include?("missing operation")]

      { %w[--resize 2x] => "--resize (write the operation without dashes: resize)", %w[-resize 2x] => "-resize (write the operation without dashes: resize)",
        %w[resize 2x --blur 2] => "--blur (write the operation without dashes: blur)", %w[--shiny resize 2x] => "--shiny" }.each do |arguments, message|
        status, _out, err = run.call(input, *arguments, "-o", File.join(dir, "x.png"))
        assert_equal [2, "retouch: unknown option: #{message}"], [status, err.lines(chomp: true).first]
      end

      copy = File.join(dir, "copy.bmp")
      assert_equal [0, "#{copy}\n", ""], run.call(input, "-o", copy)
      assert_equal Tessel.read(input).bytes, Tessel.read(copy).bytes

      wrong = { %w[flip round big] => "round: not a whole number: \"big\"", %w[blur big] => "blur: not a number: \"big\"", %w[flip --quality big] => "not a whole number: \"big\"" }
      wrong.each { |arguments, message| assert_equal [2, "", "retouch: #{message}\n"], run.call(input, *arguments, "-o", File.join(dir, "x.png")) }

      status, out, err = run.call(input, "flip", "--verbose", "-o", File.join(dir, "x.webp"))
      assert_equal [1, ""], [status, out]
      assert_include err, ".webp"

      assert_equal [0, "#{Retouch::VERSION}\n", ""], run.call("--version")
      assert_equal run.call("--version"), run.call("-v")
      assert_include run.call("resize", "--help")[1], "retouch INPUTS resize GEOMETRY"
    end
  end

  test "opaque and translucent pixels get the same colors" do
    opaque, translucent = [255, 254].map { |alpha| Tessel::Image.from_rgba(256, 1, Array.new(256) { |value| [value, 255 - value, value ^ 90, alpha] }.flatten.pack("C*")) }
    [[:brightness, 0], [:brightness, 1], [:brightness, -40], [:contrast, 0.5], [:gamma, 2.2], [:invert], [:tint, "#808080"], [:tint, "#102030"]].each do |operation|
      colors = [opaque, translucent].map { |image| Retouch::Operations.apply(image, *operation).bytes.unpack("C*").each_slice(4).to_a }
      assert_equal colors[1].map { |*color, _| [*color, 255] }, colors[0], operation.inspect
    end
    assert_equal opaque.bytes, Retouch::Operations.brightness(opaque, 0).bytes
  end

  test "color operations preserve alpha and apply deterministic LUTs" do
    image = Tessel::Image.new(2, 1)
    image[0, 0] = [255, 0, 0, 128]
    image[1, 0] = [20, 40, 60, 255]
    image.metadata["source"] = "test"

    assert_equal [54, 54, 54, 128], Retouch::Operations.grayscale(image)[0, 0]
    assert_equal [0, 255, 255, 128], Retouch::Operations.invert(image)[0, 0]
    assert_equal [30, 50, 70, 255], Retouch::Operations.brightness(image, 10)[1, 0]
    assert_equal [255, 0, 0, 64], Retouch::Operations.opacity(image, 0.5)[0, 0]
    assert_equal [255, 0, 0, 128], Retouch::Operations.tint(image, "#0000ff", amount: 0)[0, 0]
    assert_equal "test", Retouch::Operations.gamma(image, 1).metadata.fetch("source")
    assert_equal [54, 54, 54, 255], Retouch::Operations.saturate(Tessel::Image.new(1, 1, fill: "#ff0000"), 0)[0, 0]
    assert_equal [128, 128, 128, 255], Retouch::Operations.contrast(Tessel::Image.new(1, 1, fill: "#ff0000"), 0)[0, 0]
    assert_equal [181, 181, 181, 255], Retouch::Operations.gamma(Tessel::Image.new(1, 1, fill: "#808080"), 2)[0, 0]
    assert_equal [1, 129, 255, 255], Retouch::Operations.contrast(Tessel::Image.new(1, 1, fill: [64, 128, 192, 255]), 2)[0, 0]
    assert_equal [128, 0, 128, 128], Retouch::Operations.tint(image, "#0000ff", amount: 0.5)[0, 0]
    assert_raise(ArgumentError) { Retouch::Operations.gamma(image, 0) }
  end

  test "hue turns colors and keeps grays, lightness, and alpha" do
    colors = [[255, 0, 0, 255], [200, 100, 50, 128], [90, 90, 90, 255], [0, 40, 255, 255], [10, 200, 190, 0]]
    image = Tessel::Image.from_rgba(5, 1, colors.flatten.pack("C*"))
    pixels = ->(degrees) { Array.new(5) { |x| Retouch::Operations.hue(image, degrees)[x, 0] } }

    assert_equal [[0, 255, 0, 255], [50, 200, 100, 128], [90, 90, 90, 255], [255, 0, 40, 255], [190, 10, 200, 0]], pixels.call(120)
    assert_equal [255, 255, 0, 255], pixels.call(60).first
    assert_equal pixels.call(-120), pixels.call(240)
    [0, 360, -720].each { |degrees| assert_equal colors, pixels.call(degrees) }
    [nil, Float::NAN].each { |degrees| assert_raise(ArgumentError) { Retouch::Operations.hue(image, degrees) } }
  end

  test "levels map black and white to the full range" do
    image = pixels([10, 60, 200, 90], [30, 110, 250, 255])

    assert_equal [[0, 48, 255, 90], [0, 128, 255, 255]], colors(Retouch::Operations.levels(image, 30, 190))
    assert_equal [0, 110, 255, 90], Retouch::Operations.levels(image, 30, 190, gamma: 2)[0, 0]
    assert_equal image.bytes, Retouch::Operations.levels(image, 0, 255).bytes
    [[190, 30], [30, 30], [-1, 30], [30, 256], [Float::NAN, 30]].each do |black, white|
      assert_raise(ArgumentError) { Retouch::Operations.levels(image, black, white) }
    end
    assert_raise(ArgumentError) { Retouch::Operations.levels(image, 0, 255, gamma: 0) }
  end

  test "normalize stretches the used levels of all channels together" do
    image = pixels([50, 60, 100, 255], [90, 150, 70, 128], [0, 255, 255, 0])
    assert_equal [[0, 26, 128, 255], [102, 255, 51, 128], [0, 255, 255, 0]], colors(Retouch::Operations.normalize(image))

    speck = Tessel::Image.new(40, 40, fill: "#646464").fill_rect(0, 0, 40, 20, "#969696")
    speck[0, 0] = [0, 0, 0, 255]
    speck[39, 39] = [255, 255, 255, 255]
    stretched = Retouch::Operations.normalize(speck)
    assert_equal [[255, 255, 255, 255], [0, 0, 0, 255]], [stretched[1, 0], stretched[0, 39]]
    assert_equal speck.bytes, Retouch::Operations.normalize(speck, clip: 0).bytes

    [Tessel::Image.new(3, 3, fill: "#808080"), Tessel::Image.new(2, 2), Tessel::Image.new(0, 0)].each do |flat|
      assert_equal flat.bytes, Retouch::Operations.normalize(flat).bytes
    end
    [-0.1, 0.5, Float::NAN].each { |clip| assert_raise(ArgumentError) { Retouch::Operations.normalize(image, clip:) } }
    pair = Tessel::Image.from_rgba(2, 1, [50, 50, 50, 255, 150, 150, 150, 255].pack("C*"))
    assert_equal [[0, 0, 0, 255], [255, 255, 255, 255]], colors(Retouch::Operations.normalize(pair, clip: 0))
    clear = Tessel::Image.from_rgba(1, 1, [9, 90, 200, 0].pack("C*"))
    assert_equal clear.bytes, Retouch::Operations.normalize(clear).bytes
  end

  test "threshold separates ink from paper" do
    black = [0, 0, 0, 255]
    white = [255, 255, 255, 255]
    image = pixels([99, 99, 99, 255], [100, 100, 100, 255], [101, 101, 101, 7])
    assert_equal [black, white, [255, 255, 255, 7]], colors(Retouch::Operations.threshold(image, 100))
    assert_equal [black, white, [255, 255, 255, 7]], colors(Retouch::Operations.threshold(image, 99.5))
    assert_equal [white, white, [255, 255, 255, 7]], colors(Retouch::Operations.threshold(image, 0))

    # The paper is darker than the middle of the range, and a clear pixel does not count.
    scan = pixels([60, 60, 60, 255], [70, 60, 60, 255], [110, 110, 100, 255], [120, 120, 110, 255], [115, 115, 115, 255], [255, 255, 255, 0])
    assert_equal [black, black, white, white, white, [255, 255, 255, 0]], colors(Retouch::Operations.threshold(scan))
    flat = [20, 200].map { |value| colors(Retouch::Operations.threshold(pixels([value, value, value, 255]))).first }
    assert_equal [black, white], flat
    assert_equal 0, Retouch::Operations.threshold(Tessel::Image.new(0, 0)).width
    [-1, 256, Float::NAN].each { |level| assert_raise(ArgumentError) { Retouch::Operations.threshold(image, level) } }

    Dir.mktmpdir do |dir|
      image.write(File.join(dir, "in.png"))
      [%w[threshold invert], %w[threshold 100 invert]].each_with_index do |operations, index|
        output = File.join(dir, "#{index}.png")
        assert_equal 0, Retouch::CLI.run([File.join(dir, "in.png"), *operations, "-o", output], out: StringIO.new)
        assert_equal [0, 0, 0], Tessel.read(output)[2, 0].first(3)
      end
    end
  end

  test "levels and normalize work from the command line" do
    Dir.mktmpdir do |dir|
      input = File.join(dir, "in.png")
      output = File.join(dir, "out.png")
      pixels([50, 60, 100, 255], [90, 150, 70, 255]).write(input)
      assert_equal 0, Retouch::CLI.run([input, "levels", "50", "150", "--gamma", "2", "normalize", "--clip", "0", "-o", output], out: StringIO.new)
      assert_equal [[0, 81, 180, 255], [161, 255, 114, 255]], colors(Tessel.read(output))
    end
  end

  test "a pipeline names wrong arguments and options as soon as an operation is called" do
    pipeline = Retouch.from_image(Tessel::Image.new(2, 2))
    {
      -> { pipeline.quantize(4) } => "wrong number of arguments for quantize: given 1, expected 0 (options: colors:, dither:, palette:)",
      -> { pipeline.blur } => "wrong number of arguments for blur: given 0, expected 1 (options: region:)",
      -> { pipeline.background("red", "blue", "green") } => "wrong number of arguments for background: given 3, expected 1..2 (options: angle:)",
      -> { pipeline.extend(3) } => "wrong number of arguments for extend: given 1, expected 2 (options: color:, gravity:)",
      -> { pipeline.crop(0, 0, 5, 5) } => 'wrong number of arguments for crop: given 4, expected 1, such as "800x600+20+10" (options: gravity:)',
      -> { pipeline.flip(1) } => "wrong number of arguments for flip: given 1, expected 0",
      -> { pipeline.blur(4, regoin: "1x1") } => "unknown option for blur: regoin: (options: region:)"
    }.each { |call, message| assert_equal(message, assert_raise(ArgumentError, &call).message) }
    assert_nothing_raised { pipeline.spotlight("1x1", "1x1+1+1", amount: 0.5).thumbnail("1x1", filter: :nearest).to_image }
  end

  test "quantize uses Tessel palettes and preserves source alpha" do
    image = Tessel::Image.new(3, 1)
    image[0, 0] = [10, 10, 10, 255]
    image[1, 0] = [240, 240, 240, 128]
    image[2, 0] = [90, 100, 110, 0]
    result = Retouch::Operations.quantize(image, colors: 2, dither: :none)

    assert_equal([255, 128, 0], 3.times.map { |x| result[x, 0][3] })
    assert_operator Tessel::Quantize.palette_for(result, colors: 2).length, :<=, 2
    %i[ordered floyd_steinberg].each do |dither|
      assert_instance_of Tessel::Image, Retouch::Operations.quantize(image, colors: 2, dither:)
    end
    assert_raise(ArgumentError) { Retouch::Operations.quantize(image, colors: 1) }
  end

  test "blur, sharpen, and pixelate preserve dimensions and transparent edges" do
    solid = Tessel::Image.new(3, 3, fill: "#336699")
    blurred = Retouch::Operations.blur(solid, 1)
    assert_equal [3, 3], [blurred.width, blurred.height]
    assert_equal [51, 102, 153, 255], blurred[1, 1]
    assert_equal solid.bytes, Retouch::Operations.sharpen(solid, 1, amount: 0).bytes
    edge = Tessel::Image.new(5, 1)
    [0, 0, 128, 255, 255].each_with_index { |value, x| edge[x, 0] = [value, value, value, 255] }
    sharpened = Retouch::Operations.sharpen(edge, 1)
    assert_equal [0, 255], [sharpened[1, 0][0], sharpened[3, 0][0]]

    blocks = Tessel::Image.new(3, 2)
    3.times { |x| 2.times { |y| blocks[x, y] = [x * 100, y * 100, 0, 255] } }
    pixelated = Retouch::Operations.pixelate(blocks, 2)
    assert_equal [50, 50, 0, 255], pixelated[0, 0]
    assert_equal pixelated[0, 0], pixelated[1, 1]
    assert_equal [200, 50, 0, 255], pixelated[2, 0]
    assert_equal blocks.bytes, Retouch::Operations.pixelate(blocks, 1).bytes
    transparent_edge = Tessel::Image.new(2, 1)
    transparent_edge[0, 0] = [255, 0, 0, 0]
    transparent_edge[1, 0] = [0, 0, 255, 255]
    assert_equal [0, 0, 255, 128], Retouch::Operations.pixelate(transparent_edge, 2)[0, 0]
    assert_equal [0, 0, 255], Retouch::Operations.blur(transparent_edge, 1)[0, 0].first(3)
    assert_raise(ArgumentError) { Retouch::Operations.blur(blocks, 0) }
  end

  test "composites use source-over alpha and drawing clips to the image" do
    background = Tessel::Image.new(2, 2, fill: "#0000ff")
    source = Tessel::Image.new(1, 1, fill: [255, 0, 0, 128])
    combined = Retouch::Operations.overlay(background, source, x: 0, y: 0)
    assert_equal [128, 0, 127, 255], combined[0, 0]
    assert_equal [0, 0, 255, 255], combined[1, 1]
    assert_equal [0, 0, 255, 255], Retouch::Operations.overlay(background, source, opacity: 0)[1, 1]
    assert_equal [0, 0, 127, 255], Retouch::Operations.overlay(background, source, x: 0, y: 0, mode: :multiply)[0, 0]
    %i[normal multiply screen overlay darken lighten add].each do |mode|
      assert_instance_of Tessel::Image, Retouch::Operations.overlay(background, source, mode:)
    end
    base = Tessel::Image.from_rgba(3, 1, [100, 100, 100, 255, 100, 100, 100, 51, 9, 9, 9, 0].pack("C*"))
    veil = Tessel::Image.new(3, 1, fill: [200, 0, 255, 51])
    assert_equal [120, 80, 131, 255, 156, 44, 186, 92, 200, 0, 255, 51], Retouch::Operations.overlay(base, veil).bytes.bytes
    assert_equal [96, 80, 100, 255], Retouch::Operations.overlay(base, veil, mode: :multiply)[0, 0]
    transparent_background = Tessel::Image.new(2, 2)
    anchored = Retouch::Operations.overlay(transparent_background, source, gravity: :south_east)
    assert_equal [255, 0, 0, 128], anchored[1, 1]
    assert_equal [0, 0, 0, 0], anchored[0, 0]
    { north_west: [1, 1], south_east: [5, 3], south: [3, 3], center: [3, 2] }.each do |gravity, (x, y)|
      inset = Retouch::Operations.overlay(Tessel::Image.new(7, 5), source, gravity:, margin: 1)
      assert_equal [255, 0, 0, 128], inset[x, y], gravity
    end
    assert_equal [255, 0, 0, 128], Retouch::Operations.overlay(Tessel::Image.new(7, 5), source, x: 0, gravity: :south, margin: 1)[0, 3]

    outlined = Retouch::Operations.rect(Tessel::Image.new(5, 5), 1, 1, 3, 3, "#ffffff")
    assert_equal [255, 255, 255, 255], outlined[1, 1]
    assert_equal [0, 0, 0, 0], outlined[2, 2]
    filled = Retouch::Operations.rect(Tessel::Image.new(3, 3), 0, 0, 2, 2, "#ffffff", fill: true)
    assert_equal [255, 255, 255, 255], filled[1, 1]
    assert_equal [0, 0, 0, 0], filled[2, 2]
    arrow = Retouch::Operations.arrow(Tessel::Image.new(5, 3), 0, 1, 4, 1, "#ffffff", head: 0)
    assert_equal [255, 255, 255, 255], arrow[2, 1]
    assert_raise(ArgumentError) { Retouch::Operations.overlay(background, source, mode: :unknown) }
  end

  test "multi-image operations return layouts and exact diff ratios" do
    red = Tessel::Image.new(2, 1, fill: "#ff0000")
    green = Tessel::Image.new(1, 2, fill: "#00ff00")
    vertical = Retouch::Operations.append([red, green], gap: 1, background: "#000000")
    assert_equal [2, 4], [vertical.width, vertical.height]
    assert_equal [255, 0, 0, 255], vertical[0, 0]
    horizontal = Retouch::Operations.append([red, green], direction: :horizontal)
    assert_equal [3, 2], [horizontal.width, horizontal.height]
    montage = Retouch::Operations.montage([red, green], columns: 2, gap: 1)
    assert_equal [4, 2], [montage.width, montage.height]
    sheet, cells = Retouch::Operations.spritesheet([red, green], max_width: 3, gap: 1)
    assert_equal([[0, 0], [0, 2]], cells.map { |cell| [cell[:x], cell[:y]] })
    assert_equal [2, 4], [sheet.width, sheet.height]
    atlas_images = [Tessel::Image.new(2, 2, fill: "#111111"), Tessel::Image.new(1, 1, fill: "#222222"), Tessel::Image.new(2, 1, fill: "#333333")]
    before = Tessel::Image.from_rgba(3, 1, [10, 10, 10, 255, 10, 10, 10, 255, 10, 10, 10, 255].pack("C*"))
    after = Tessel::Image.from_rgba(3, 1, [10, 10, 10, 255, 10, 13, 10, 255, 10, 10, 10, 250].pack("C*"))
    difference = Retouch::Operations.diff(before, after, threshold: 3, color: "#ff0000")
    assert_equal [0, 0, 0, 0, 0, 0, 0, 0, 255, 0, 0, 255], difference[:image].bytes.bytes
    assert_equal 1, difference[:pixels]
    assert_equal 2, Retouch::Operations.diff(before, after)[:pixels]
    atlas, atlas_cells = Retouch::Operations.spritesheet(atlas_images, max_width: 3)
    assert_equal [3, 3], [atlas.width, atlas.height]
    atlas_cells.combination(2) do |left, right|
      assert_false(left[:x] < right[:x] + right[:width] && right[:x] < left[:x] + left[:width] && left[:y] < right[:y] + right[:height] && right[:y] < left[:y] + left[:height])
    end

    changed = red.dup
    changed[1, 0] = "#0000ff"
    difference = Retouch::Operations.diff(red, changed)
    assert_equal 1, difference[:pixels]
    assert_equal 0.5, difference[:rate]
    assert_equal [0, 0, 0, 0], difference[:image][0, 0]
    assert_equal [255, 0, 255, 255], difference[:image][1, 0]
    assert_equal 0, Retouch::Operations.diff(red, changed, threshold: 255)[:pixels]
    assert_equal 1, Retouch::Operations.diff(red, changed, threshold: 254)[:pixels]
    assert_raise(ArgumentError) { Retouch::Operations.diff(red, changed, threshold: 256) }
    assert_raise(ArgumentError) { Retouch::Operations.diff(red, green) }
  end

  test "batch expands templates, prevents collisions, and writes in parallel" do
    Dir.mktmpdir do |dir|
      first = File.join(dir, "a.png")
      second = File.join(dir, "b.png")
      sample_image.write(first)
      sample_image.write(second)
      template = File.join(dir, "out", "{name}-{index:02}.png")
      outputs = Retouch.batch([first, second], to: template, jobs: 2, &:grayscale)

      assert_equal(["a-00.png", "b-01.png"], outputs.map { |path| File.basename(path) })
      assert_equal 54, Retouch.open(outputs.first).to_image[0, 0][0]
      assert_raise(Retouch::Error) { Retouch.batch([first, second], to: File.join(dir, "same.png")) { |pipeline| pipeline } }
      assert_equal [first, second], Retouch::Batch.expand([first, second])
      assert_equal "a-007.png", File.basename(Retouch::Batch.output_path("{name}-{index:03}.png", first, 7))
    end
  end

  test "batch rejects output paths that alias through symlinked directories" do
    Dir.mktmpdir do |directory|
      first_dir = File.join(directory, "first")
      second_dir = File.join(directory, "second")
      FileUtils.mkdir_p(File.join(first_dir, "out"))
      FileUtils.mkdir_p(second_dir)
      File.symlink(File.join(first_dir, "out"), File.join(second_dir, "out"))
      inputs = [first_dir, second_dir].map do |dir|
        path = File.join(dir, "image.png")
        sample_image.write(path)
        path
      end

      assert_raise(Retouch::Error) do
        Retouch.batch(inputs, to: "{dir}/out/{name}.png", jobs: 2, &:grayscale)
      end
      assert_false File.exist?(File.join(first_dir, "out", "image.png"))
    end
  end

  test "batch rejects existing outputs that are hard links to one file" do
    Dir.mktmpdir do |directory|
      inputs = %w[first second].map do |name|
        input_dir = File.join(directory, name)
        FileUtils.mkdir_p(File.join(input_dir, "out"))
        path = File.join(input_dir, "image.png")
        sample_image.write(path)
        path
      end
      first_output = File.join(directory, "first", "out", "image.png")
      second_output = File.join(directory, "second", "out", "image.png")
      sample_image.write(first_output)
      File.link(first_output, second_output)

      assert_raise(Retouch::Error) do
        Retouch::Batch.run(inputs, to: "{dir}/out/{name}.png", force: true, dry_run: true)
      end
    end
  end

  test "CLI supports color operations, multi-image output, and batch templates" do
    Dir.mktmpdir do |dir|
      first = File.join(dir, "one.png")
      second = File.join(dir, "two.png")
      sample_image.write(first)
      sample_image.write(second)
      out = StringIO.new
      err = StringIO.new
      color_output = File.join(dir, "gray.png")
      assert_equal 0, Retouch::CLI.run([first, "grayscale", "-o", color_output], out:, err:)
      assert_equal Tessel.read(color_output)[0, 0][0], Tessel.read(color_output)[0, 0][1]

      appended = File.join(dir, "append.png")
      assert_equal 0, Retouch::CLI.run([first, second, "append", "--direction", "horizontal", "-o", appended], out:, err:)
      assert_equal 4, Tessel.read(appended).width

      difference = File.join(dir, "diff.png")
      assert_equal 0, Retouch::CLI.run([first, second, "diff", "-o", difference], out:, err:)
      assert_true File.file?(difference)

      atlas = File.join(dir, "atlas.png")
      assert_equal 0, Retouch::CLI.run([first, second, "spritesheet", "--max-width", "4", "-o", atlas], out:, err:)
      assert_true File.file?(atlas)
      assert_true File.file?(File.join(dir, "atlas.json"))
      placements = JSON.parse(File.read(File.join(dir, "atlas.json")))
      indices = placements.map { |item| item.fetch("index") }
      assert_equal [0, 1], indices

      batch_template = File.join(dir, "thumbs", "{name}.png")
      assert_equal 0, Retouch::CLI.run([File.join(dir, "*.png"), "thumbnail", "1x", "-o", batch_template], out:, err:)
      assert_true File.file?(File.join(dir, "thumbs", "one.png"))
    end
  end

  test "a folder stands for its images in the order of their numbers" do
    Dir.mktmpdir do |dir|
      %w[f10.png f9.png f1.PNG .hidden.png].each_with_index { |name, index| File.binwrite(File.join(dir, name), Tessel::PNG.encode(Tessel::Image.new(1, 1, fill: [index, 0, 0, 255]))) }
      File.write(File.join(dir, "notes.txt"), "text")
      reds = ->(image) { Array.new(image.width) { |x| image[x, 0][0] } }

      assert_equal [2, 1, 0], reds.call(Retouch.append(dir, direction: :horizontal).to_image)
      assert_equal [1, 0], reds.call(Retouch.append(File.join(dir, "f{10,9}.png"), direction: :horizontal).to_image)
      out = StringIO.new
      assert_equal 0, Retouch::CLI.run([dir, "invert", "-o", File.join(dir, "out", "{index}-{name}.png")], out:, err: StringIO.new)
      assert_equal(%w[0-f1.png 1-f9.png 2-f10.png], out.string.lines.map { |line| File.basename(line.chomp) })
      assert_equal 0, Retouch::CLI.run([dir, "invert", "-o", File.join(dir, "same/")], out: StringIO.new, err: StringIO.new)
      assert_equal %w[f1.PNG f10.png f9.png], Dir.children(File.join(dir, "same")).sort

      brackets = File.join(dir, "photos [1] {a}")
      File.rename(File.join(dir, "same"), brackets)
      assert_equal [2, 1, 0].map { |red| 255 - red }, reds.call(Retouch.append(brackets, direction: :horizontal).to_image)
    end
  end

  test "rotation keeps the area, the colors, and the transparent parts of an image" do
    square = Tessel::Image.new(40, 30, fill: "#c86432")
    [10, 45, 137.5, -30].each do |angle|
      pixels = Retouch::Operations.rotate(square, angle).bytes.unpack("C*").each_slice(4).to_a
      assert_in_delta 1200, pixels.sum(&:last) / 255.0, 12
      assert_equal [[200, 100, 50]], pixels.reject { |pixel| pixel.last.zero? }.map { |pixel| pixel.first(3) }.uniq
      assert_operator pixels.map(&:last).uniq.length, :>, 4

      mixed = Retouch::Operations.rotate(square, angle, background: "#ffffff").bytes.unpack("C*").each_slice(4).to_a
      assert_equal [255], mixed.map(&:last).uniq
      assert_in_delta 1200, mixed.sum { |pixel| (255 - pixel[2]) / 205.0 }, 12
    end

    hole = square.dup
    hole.fill_rect(10, 5, 20, 20, [0, 0, 0, 0])
    turned = Retouch::Operations.rotate(hole, 45, background: "#ffffff")
    assert_equal [0, 0, 0, 0], turned[turned.width / 2, turned.height / 2]
    assert_equal [255, 255, 255, 255], turned[0, 0]
    assert_equal 2, Retouch::Operations.rotate(Tessel::Image.new(1, 1), 45).width
  end

  test "text warns about characters that the font does not have" do
    errors = $stderr
    $stderr = StringIO.new
    image = Tessel::Image.new(80, 20)
    Retouch::Operations.text(image, "Tokyo")
    Retouch::Operations.text(image, "Café – Straße")
    assert_equal "", $stderr.string
    Retouch::Operations.text(image, "売上 2 売")
    assert_match(/\ARetouch has no letter shapes for 売 上; pass a font with these characters\.( Find one with: glyphic fonts --for '売上')?\n\z/, $stderr.string)
  ensure
    $stderr = errors
  end

  test "the warning about missing characters names ten of them" do
    errors = $stderr
    $stderr = StringIO.new
    Retouch::Operations.text(Tessel::Image.new(80, 20), "一二三四五六七八九十百")
    assert_include $stderr.string, "for 一 二 三 四 五 六 七 八 九 十; pass a font"
    assert_include $stderr.string, "Find one with: glyphic fonts --for '一二三四五六七八九十'" if Glyphic.respond_to?(:system_fonts)
  ensure
    $stderr = errors
  end

  test "a picture answers only to the names of operations" do
    picture = Retouch.from_image(Tessel::Image.new(2, 2))
    assert_respond_to picture, :blur
    assert_not_respond_to picture, :blurr
    assert_raise(NoMethodError) { picture.blurr(2) }
    assert_raise(NoMethodError) { picture.blur(2) { nil } }
  end

  test "a crop after resizing stays inside of the image" do
    random = Random.new(2)
    image = Tessel::Image.from_rgba(8, 16, random.bytes(8 * 16 * 4))
    [image, Retouch::Operations.rotate(image, 90)].each do |source|
      resize = ->(geometry, **options) { Retouch::Operations.resize(source, geometry, **options).bytes }
      assert_equal resize.call("4x4^", gravity: :north_west), resize.call("4x4^-5-5")
      assert_equal resize.call("4x4^", gravity: :south_east), resize.call("4x4^+9+9")
    end
  end

  test "ellipses fill their area with smooth edges" do
    black = Tessel::Image.new(40, 30, fill: "#000000")
    levels = ->(image) { image.bytes.unpack("N*").map { |pixel| pixel >> 24 }.each_slice(40).to_a }
    full = levels.call(Retouch::Operations.ellipse(black, 5, 4, 30, 20, "#ffffff", fill: true))
    ring = levels.call(Retouch::Operations.ellipse(black, 5, 4, 30, 20, "#ffffff", line_width: 3))

    assert_in_delta Math::PI * 15 * 10, full.flatten.sum / 255.0, 1
    assert_in_delta Math::PI * ((15 * 10) - (12 * 7)), ring.flatten.sum / 255.0, 1
    assert_equal [255, 0, 0, 255], [ring[14][6], ring[14][20], ring[3][20], ring[5][20]]
    turned = full[4..23].reverse.map { |row| [*row[0, 5], *row[5, 30].reverse, *row[35, 5]] }
    assert_equal full[4..23], turned
    # Outside of the image, nothing is drawn.
    assert_equal black.bytes, Retouch::Operations.ellipse(black, 100, -90, 30, 20, "#ffffff").bytes
    assert_raise(ArgumentError) { Retouch::Operations.ellipse(black, 0, 0, 0, 5) }
    assert_raise(ArgumentError) { Retouch::Operations.ellipse(black, 0, 0, 5, 5, line_width: 0) }
  end

  test "sepia gives the colors of CSS and keeps alpha" do
    image = Tessel::Image.from_rgba(3, 1, [255, 255, 255, 255, 200, 40, 90, 128, 0, 0, 0, 0].pack("C*"))
    assert_equal [255, 255, 239, 255, 126, 112, 88, 128, 0, 0, 0, 0], Retouch::Operations.sepia(image).bytes.bytes
    assert_equal image.bytes, Retouch::Operations.sepia(image, amount: 0).bytes
    assert_raise(ArgumentError) { Retouch::Operations.sepia(image, amount: 2) }
  end

  test "badges have a readable label in the middle of a disc" do
    image = Tessel::Image.new(80, 80, fill: "#00ff00")
    draw = ->(label, color) { Retouch::Operations.badge(image, label, 40, 40, color, size: 48) }
    pixels = ->(result, color) { (0...80).to_a.product((0...80).to_a).select { |x, y| result[x, y] == color } }

    [["#1111aa", [255] * 4], ["#ffee88", [0, 0, 0, 255]]].each do |color, text_color|
      letters = pixels.call(draw.call(8, color), text_color)
      assert_operator letters.length, :>, 50
      letters.transpose.each { |places| assert_in_delta 39.5, places.minmax.sum / 2.0, 1.5 }
    end
    wide = pixels.call(draw.call("1000", "#1111aa"), [255] * 4).map(&:first).minmax
    assert_operator wide.last - wide.first, :<=, 33
    assert_operator pixels.call(draw.call(".", "#1111aa"), [255] * 4).length, :<, 150
    corners = pixels.call(draw.call(1, "#1111aa"), [0, 255, 0, 255])
    assert_equal [0, 79], corners.map(&:first).minmax
    assert_include corners, [17, 17]
    assert_raise(ArgumentError) { draw.call(" ", "#1111aa") }
    assert_raise(ArgumentError) { Retouch::Operations.badge(image, 1, 40, 40, size: 7) }
  end

  test "colorblind makes colors similar that people without one kind of cone confuse" do
    see = lambda do |type, red, green, blue|
      Retouch::Operations.colorblind(Tessel::Image.new(1, 1, fill: [red, green, blue, 90]), *type)[0, 0]
    end
    [nil, :protanopia, "deuteranopia", :tritanopia].each do |type|
      [0, 1, 7, 100, 254, 255].each { |gray| assert_equal [gray, gray, gray, 90], see.call(type, gray, gray, gray) }
    end
    assert_equal [163, 144, 0, 90], see.call(nil, 255, 0, 0)
    assert_equal [109, 95, 0, 90], see.call(:protanopia, 255, 0, 0)
    distance = ->(type) { see.call(type, 225, 29, 72).zip(see.call(type, 22, 163, 74)).sum { |one, other| (one - other).abs } }
    assert_operator distance.call(:deuteranopia), :<, 40
    assert_operator distance.call(:tritanopia), :>, 300
    assert_match(/unknown kind of color blindness: red; use protanopia/, assert_raise(ArgumentError) { see.call(:red, 1, 2, 3) }.message)
  end

  test "perspective makes an area with four corners straight" do
    random = Random.new(1)
    noise = Tessel::Image.from_rgba(12, 8, Array.new(96) { (random.rand(1 << 24) << 8) | 255 }.pack("N*"))
    straight = ->(image, *corners, **options) { Retouch::Operations.perspective(image, *corners, **options) }
    assert_equal noise.bytes, straight.call(noise, 0, 0, 12, 0, 12, 8, 0, 8).bytes
    assert_equal noise.crop(3, 2, 6, 5).bytes, straight.call(noise, 3, 2, 9, 2, 9, 7, 3, 7).bytes
    assert_equal Retouch::Operations.rotate(noise, -90).bytes, straight.call(noise, 12, 0, 12, 8, 0, 8, 0, 0).bytes

    # The line in the middle of a square is where its diagonals cross on the photo, far above half of the height.
    road = Tessel::Image.new(100, 100, fill: "#404040")
    road.fill_rect(0, 0, 100, 17, "#ffffff")
    flat = straight.call(road, 40, 0, 60, 0, 100, 100, 0, 100, size: "50x40")
    assert_equal [50, 40], [flat.width, flat.height]
    assert_operator (Array.new(40) { |y| flat[25, y][0] }.index { |red| red < 160 } - 20).abs, :<=, 1

    clear = Tessel::Image.new(12, 8, fill: [200, 100, 50, 0])
    clear[5, 4] = [200, 100, 50, 255]
    assert_equal [[200, 100, 50]], straight.call(clear, 0, 0, 12, 1, 11, 8, 1, 7).bytes.unpack("C*").each_slice(4).filter_map { |pixel| pixel.first(3) if pixel[3].positive? }.uniq

    assert_match(/four corners/, assert_raise(ArgumentError) { straight.call(noise, 0, 0, 12, 0, 12, 8) }.message)
    assert_match(/clockwise/, assert_raise(ArgumentError) { straight.call(noise, 0, 0, 0, 8, 12, 8, 12, 0) }.message)
    assert_match(/12x8 pixels/, assert_raise(ArgumentError) { straight.call(noise, 0, 0, 13, 0, 12, 8, 0, 8) }.message)
    assert_match(/size must be/, assert_raise(ArgumentError) { straight.call(noise, 0, 0, 12, 0, 12, 8, 0, 8, size: "50%") }.message)
  end

  test "images can be edited inside of a Ractor" do
    omit("needs Ractor#value") unless defined?(Ractor) && Ractor.method_defined?(:value)
    omit("needs the constants of Tessel to be frozen") unless Ractor.shareable?(Tessel::Quantize.const_get(:MATRIX))

    script = <<~RUBY
      Warning[:experimental] = false
      module Work
        def self.call(image)
          Retouch.from_image(image).resize("50%").grayscale.saturate(2).rotate(20).crop("5x5", gravity: :center).blur(1).border(1, "#ff0000").colorblind.quantize(colors: 4).to_image.bytes
        end
      end
      image = Tessel::Image.new(20, 20, fill: "#336699").tap { |canvas| canvas.fill_rect(2, 2, 9, 9, "#ffcc00") }
      print Array.new(2) { Ractor.new(image) { |copy| Work.call(copy) } }.map(&:value).all?(Work.call(image))
    RUBY
    paths = [File.expand_path("../lib", __dir__), *$LOAD_PATH.grep(/tessel/)].flat_map { |path| ["-I", path] }
    assert_equal "true", IO.popen([RbConfig.ruby, *paths, "-rretouch", "-e", script], &:read)
  end

  test "normalmap tells where a surface of heights faces" do
    # Heights that rise by one pixel for each pixel to the right, and by as much downward.
    slope = ->(&gray) { Tessel::Image.new(8, 8).tap { |image| 8.times { |y| 8.times { |x| image[x, y] = [*[gray.call(x, y)] * 3, 255] } } } }
    half = ((Math.sqrt(0.5) + 1) * 127.5).round
    right = slope.call { |x, _| x * 30 }
    down = slope.call { |_, y| y * 30 }
    map = ->(image, **options) { Retouch::Operations.normalmap(image, height: 8.5, **options) }

    assert_equal [255 - half, 128, half, 255], map.call(right)[4, 4]
    assert_equal [128, half, half, 255], map.call(down)[4, 4]
    assert_equal [half, 128, half, 255], map.call(right, height: -8.5)[4, 4]
    assert_equal [128, 128, 255, 255], map.call(slope.call { 90 })[0, 0]
    # The first column of a tile continues the last one, which is far higher.
    assert_operator map.call(right)[0, 4][0], :<, 128
    assert_operator map.call(right, tile: true)[0, 4][0], :>, 128
    assert_equal([1, 1], map.call(Tessel::Image.new(1, 1)).then { |image| [image.width, image.height] })
    assert_raise(ArgumentError) { map.call(right, height: Float::NAN) }
  end

  test "the command runs every operation for one image" do
    examples = {
      "resize" => %w[50%], "thumbnail" => %w[4x], "crop" => %w[3x3+1+1], "rotate" => %w[30], "colorblind" => %w[tritanopia], "perspective" => %w[1 1 7 0 8 8 0 7 --size 6x4], "pad" => %w[1 --color #ff0000],
      "extend" => %w[12 10 --color #0000ff --gravity south-east], "border" => %w[1 #ff0000], "brightness" => %w[10], "contrast" => %w[1.2], "gamma" => %w[1.2],
      "levels" => %w[10 200], "saturate" => %w[1.5], "hue" => %w[-90], "tint" => %w[#ff0000], "opacity" => %w[0.5], "transparent" => %w[#ff0000], "blur" => %w[1],
      "sharpen" => %w[1], "pixelate" => %w[2], "normalmap" => %w[--height 4 --tile], "spotlight" => %w[2x2+1+1 1x1+5+5], "text" => %w[a], "rect" => %w[1 1 4 4 #ff0000 --fill],
      "sepia" => %w[--amount 0.5], "ellipse" => %w[1 1 6 6 #ff0000 --line-width 2], "arrow" => %w[0 0 6 6 #ff0000], "badge" => %w[1 4 4 --size 8], "round" => %w[2], "shadow" => %w[1], "background" => %w[#ff0000 #0000ff --angle 45]
    }
    Dir.mktmpdir do |dir|
      input, output = %w[in.png out.png].map { |name| File.join(dir, name) }
      Tessel::Image.new(8, 8, fill: "#336699").write(input)
      (Retouch::Pipeline::OPERATIONS.map(&:to_s) & Retouch::CLI::OPERATIONS).each do |operation|
        arguments = %w[overlay watermark].include?(operation) ? [input] : examples.fetch(operation, [])
        err = StringIO.new
        # The operation that follows must not be taken for a color.
        assert_equal 0, Retouch::CLI.run([input, operation, *arguments, "flip", "-o", output, "--force"], out: StringIO.new, err:), "#{operation}: #{err.string}"
      end

      assert_equal 0, Retouch::CLI.run([input, "border", "1", "flip", "-o", output, "--force"], out: StringIO.new, err: StringIO.new)
      assert_equal [0, 0, 0, 255], Tessel.read(output)[0, 0]
      extended = Retouch.open(input).extend(12, 10).to_image
      assert_equal [12, 10], [extended.width, extended.height]
      assert_kind_of Comparable, Retouch.open(input).extend(Comparable)

      next unless defined?(Tessel::Color::NAMED) # Color names need Tessel 0.4.0.

      assert_equal 0, Retouch::CLI.run([input, "border", "1", "red", "-o", output, "--force"], out: StringIO.new, err: StringIO.new)
      assert_equal [255, 0, 0, 255], Tessel.read(output)[0, 0]
    end
  end

  test "the command passes every argument and option on" do
    random = Random.new(3)
    image = Tessel::Image.from_rgba(16, 12, Array.new(192) { [*random.bytes(3).bytes, [255, 255, 90].sample(random:)] }.flatten.pack("C*"))
    small = Tessel::Image.new(4, 3, fill: "#ff800080")
    Dir.mktmpdir do |dir|
      input, badge, output = %w[in.png small.png out.png].map { |name| File.join(dir, name) }
      image.write(input)
      small.write(badge)
      calls = {
        %w[resize 6x5^ --filter bicubic --gravity south-east] => [:resize, "6x5^", { filter: :bicubic, gravity: :south_east }],
        %w[thumbnail 6x5^ --filter nearest --gravity west] => [:thumbnail, "6x5^", { filter: :nearest, gravity: :west }],
        %w[crop 5x4 --gravity east] => [:crop, "5x4", { gravity: :east }],
        %w[rotate 20.5 --background #112233] => [:rotate, 20.5, { background: "#112233" }],
        %w[perspective 1 0.5 15 2 14 11 2 10 --size 9x7] => [:perspective, 1, 0.5, 15, 2, 14, 11, 2, 10, { size: "9x7" }],
        %w[pad 3 --color #112233] => [:pad, 3, { color: "#112233" }],
        %w[extend 20 30 --color #112233 --gravity north] => [:extend, 20, 30, { color: "#112233", gravity: :north }],
        %w[border 2 #112233] => [:border, 2, "#112233"],
        %w[trim --fuzz 200 --color #ffffff] => [:trim, { fuzz: 200, color: "#ffffff" }],
        %w[brightness 12.5] => [:brightness, 12.5], %w[contrast 1.5] => [:contrast, 1.5], %w[gamma 1.5] => [:gamma, 1.5], %w[saturate 1.5] => [:saturate, 1.5], %w[hue 33] => [:hue, 33], %w[opacity 0.4] => [:opacity, 0.4],
        %w[levels 10 200 --gamma 1.4] => [:levels, 10, 200, { gamma: 1.4 }],
        %w[normalize --clip 0.2] => [:normalize, { clip: 0.2 }],
        %w[threshold 90] => [:threshold, 90], %w[threshold] => [:threshold],
        %w[colorblind tritanopia] => %i[colorblind tritanopia], %w[colorblind] => [:colorblind],
        %w[sepia --amount 0.3] => [:sepia, { amount: 0.3 }],
        %w[tint #112233 --amount 0.3] => [:tint, "#112233", { amount: 0.3 }],
        %w[transparent #808080 --fuzz 90] => [:transparent, "#808080", { fuzz: 90 }],
        %w[quantize --colors 5 --dither floyd-steinberg] => [:quantize, { colors: 5, dither: :floyd_steinberg }],
        %w[blur 1.2 --region 8x8+2+1] => [:blur, 1.2, { region: "8x8+2+1" }],
        %w[sharpen 1.2 --amount 0.4] => [:sharpen, 1.2, { amount: 0.4 }],
        %w[pixelate 3 --region 8x8+2+1] => [:pixelate, 3, { region: "8x8+2+1" }],
        %w[normalmap --height 5.5 --tile] => [:normalmap, { height: 5.5, tile: true }],
        %w[spotlight 4x4+1+1 3x3+9+6 --amount 0.3 --color #ff0000] => [:spotlight, "4x4+1+1", "3x3+9+6", { amount: 0.3, color: "#ff0000" }],
        ["overlay", badge, "--x", "3", "--y", "5", "--opacity", "0.7", "--mode", "multiply"] => [:overlay, small, { x: 3, y: 5, opacity: 0.7, mode: :multiply }],
        ["watermark", badge, "--gravity", "south-west", "--margin", "2"] => [:watermark, small, { gravity: :south_west, margin: 2 }],
        %w[text Hi --x 2 --y 3 --size 8 --color #ff0000 --background #00ff00 --padding 1] => [:text, "Hi", { x: 2, y: 3, size: 8, color: "#ff0000", background: "#00ff00", padding: 1 }],
        %w[text Hi --at north-east --size 7 --no-antialias] => [:text, "Hi", { at: :north_east, size: 7, antialias: false }],
        %w[rect 2 1 9 8 #ff0000 --line-width 2] => [:rect, 2, 1, 9, 8, "#ff0000", { line_width: 2 }], %w[rect 2 1 9 8 --fill] => [:rect, 2, 1, 9, 8, { fill: true }],
        %w[ellipse 2 1 9 8 #ff0000 --line-width 2] => [:ellipse, 2, 1, 9, 8, "#ff0000", { line_width: 2 }], %w[ellipse 2 1 9 8 --fill] => [:ellipse, 2, 1, 9, 8, { fill: true }],
        %w[arrow 1 2 13 9 #ff0000 --width 2 --head 4.5] => [:arrow, 1, 2, 13, 9, "#ff0000", { width: 2, head: 4.5 }], %w[arrow 1 2 13 9] => [:arrow, 1, 2, 13, 9],
        %w[badge 7 8 6 #1111aa --size 11 --text-color #ffff00] => [:badge, 7, 8, 6, "#1111aa", { size: 11, text_color: "#ffff00" }], %w[badge 7 8 6] => [:badge, 7, 8, 6],
        %w[round 4] => [:round, 4],
        %w[shadow 1.5 --color #ff0000 --x 3 --y -2] => [:shadow, 1.5, { color: "#ff0000", x: 3, y: -2 }],
        %w[background #ff0000 #0000ff --angle 30] => [:background, "#ff0000", "#0000ff", { angle: 30 }], %w[background #ff0000] => [:background, "#ff0000"],
        %w[grayscale] => [:grayscale], %w[invert] => [:invert], %w[flip] => [:flip], %w[flop] => [:flop]
      }
      assert_equal Retouch::Pipeline::OPERATIONS.sort, calls.values.map(&:first).uniq.sort
      calls.each do |arguments, (name, *values)|
        options = values.last.is_a?(Hash) ? values.pop : {}
        err = StringIO.new
        assert_equal 0, Retouch::CLI.run([input, *arguments, "-o", output, "--force"], out: StringIO.new, err:), err.string
        expected = Retouch.from_image(image).public_send(name, *values, **options).to_image
        written = Tessel.read(output)
        assert_equal [expected.width, expected.height, expected.bytes], [written.width, written.height, written.bytes], arguments.join(" ")
      end

      {
        %w[montage --cols 1 --tile 9x9 --gap 2 --background #112233] => [:montage, { cols: 1, tile: "9x9", gap: 2, background: "#112233" }],
        %w[montage --label] => [:montage, { labels: %w[in.png small.png] }],
        %w[append --direction horizontal --gap 3 --background #112233] => [:append, { direction: :horizontal, gap: 3, background: "#112233" }],
        %w[spritesheet --max-width 17 --gap 1 --background #112233] => [:spritesheet, { max_width: 17, gap: 1, background: "#112233" }]
      }.each do |arguments, (name, options)|
        assert_equal 0, Retouch::CLI.run([input, badge, *arguments, "-o", output, "--force"], out: StringIO.new, err: StringIO.new)
        expected, places = Retouch::Operations.public_send(name, [image, small], **options)
        written = Tessel.read(output)
        assert_equal [expected.width, expected.height, expected.bytes], [written.width, written.height, written.bytes], arguments.join(" ")
        assert_equal JSON.parse(JSON.generate(places)), JSON.parse(File.read(File.join(dir, "out.json"))) if places
      end

      other = image.dup.fill_rect(0, 0, 3, 4, "#000000")
      other.write(badge)
      out = StringIO.new
      assert_equal 0, Retouch::CLI.run([input, badge, "diff", "--threshold", "90.5", "--color", "#00ff00", "-o", output, "--force"], out:, err: StringIO.new)
      expected = Retouch::Operations.diff(image, other, threshold: 90.5, color: "#00ff00")
      assert_equal expected[:image].bytes, Tessel.read(output).bytes
      assert_equal "#{format("%.2f", expected[:pixels] * 100 / 192.0)}% pixels differ\n#{output}\n", out.string
    end
  end

  test "the command explains what is missing or wrong" do
    Dir.mktmpdir do |dir|
      input, output = %w[in.png out.png].map { |name| File.join(dir, name) }
      sample_image.write(input)
      messages = {
        [input, "resize", "-o", output] => "missing argument: geometry", [input, "resize", "1x", "-o"] => "missing argument: -o", [input, "flip", "--level"] => "missing argument: --level",
        [input, "perspective", "1", "1", "2", "-o", output] => "missing argument: y2", [input, "rect", "1", "1", "2", "-o", output] => "missing argument: height", [input, "arrow", "1", "1", "2", "-o", output] => "missing argument: y2",
        [input, "badge", "-o", output] => "missing argument: label", [input, "levels", "3", "-o", output] => "missing argument: white", [input, "tint", "-o", output] => "missing argument: color",
        [input, "spotlight", "-o", output] => "missing argument: region", [input, "overlay", "-o", output] => "missing argument: overlay image", [input, "text", "-o", output] => "missing argument: text",
        [input, "blur", "1", "--region", "-o", output] => "missing argument: region", [input, input, "animate", "-o", "x.gif"] => "missing argument: --fps or --delay",
        [input, "blur", "1", "--regoin", "2x2", "-o", output] => "unknown option: --regoin",
        [input, "flip", "--level", "10"] => "PNG level must be between 0 and 9", [input, "flip", "--level", "-1"] => "PNG level must be between 0 and 9",
        [input, "flip", "--quality", "101"] => "JPEG quality must be between 1 and 100", [input, "flip", "--jobs", "0"] => "jobs must be positive",
        ["flip", "-o", output] => "at least one input file is required", [input, "flip"] => "an output path with -o is required",
        [input, "append", "-o", output] => "append expects at least two images", [input, input, input, "diff", "-o", output] => "diff expects exactly two images",
        [input, input, "append", "flip", "-o", output] => "append must be the only operation in its command",
        [File.join(dir, "*.bmp"), "flip", "-o", output] => "no input files matched", [File.join(dir, "*.bmp"), "append", "-o", output] => "no input files matched",
        [input, input, "flip", "-o", output] => "batch output must be a folder such as out/ or a template such as {name}.png",
        ["info"] => "info expects an input file", ["info", File.join(dir, "*.bmp")] => "no input files matched"
      }
      messages.each do |arguments, message|
        out = StringIO.new
        err = StringIO.new
        assert_equal [2, "", "retouch: #{message}"], [Retouch::CLI.run(arguments, out:, err:), out.string, err.string.lines(chomp: true).first], arguments.inspect
      end
      assert_equal ["in.png"], Dir.children(dir)
    end
  end

  test "montage and append center images of any size in their cells" do
    random = Random.new(4)
    images = Array.new(7) { |index| Tessel::Image.new(random.rand(2..9), random.rand(2..9), fill: [index * 30, 200, 90, 255]) }
    draw = lambda do |width, height, places|
      Tessel::Image.new(width, height, fill: "#112233").tap { |sheet| images.zip(places) { |image, (x, y)| sheet.blit(image, x, y) } }
    end
    same = ->(expected, actual) { assert_equal [expected.width, expected.height, expected.bytes], [actual.width, actual.height, actual.bytes] }

    [1, 3, 7, 9].product([0, 2]).each do |columns, gap|
      cells = images.each_slice(columns).to_a
      widths = cells.first.each_index.map { |column| cells.filter_map { |row| row[column]&.width }.max }
      heights = cells.map { |row| row.map(&:height).max }
      places = images.each_with_index.map do |image, index|
        row, column = index.divmod(columns)
        [widths.first(column).sum + (gap * column) + ((widths[column] - image.width) / 2), heights.first(row).sum + (gap * row) + ((heights[row] - image.height) / 2)]
      end
      expected = draw.call(widths.sum + (gap * (widths.length - 1)), heights.sum + (gap * (heights.length - 1)), places)
      same.call(expected, Retouch::Operations.montage(images, columns:, gap:, background: "#112233"))
    end
    same.call(Retouch::Operations.montage(images, cols: 3), Retouch::Operations.montage(images))

    { vertical: %i[width height], horizontal: %i[height width] }.each do |direction, (across, along)|
      size = images.map(&across).max
      starts = images.each_index.map { |index| images.first(index).sum(&along) + (3 * index) }
      places = images.zip(starts).map { |image, start| [((size - image.public_send(across)) / 2.0).round, start] }
      sides = [size, images.sum(&along) + 18]
      flip = direction == :horizontal
      same.call(draw.call(*(flip ? sides.reverse : sides), flip ? places.map(&:reverse) : places), Retouch::Operations.append(images, direction:, gap: 3, background: "#112233"))
    end
    [{ gap: -1 }, { columns: 0 }].each { |options| assert_raise(ArgumentError) { Retouch::Operations.montage(images, **options) } }
    [{ gap: -1 }, { direction: :diagonal }].each { |options| assert_raise(ArgumentError) { Retouch::Operations.append(images, **options) } }
    [[], [Tessel::Image.new(0, 3)], [Tessel::Image.new(3, 0)]].each { |wrong| assert_raise(ArgumentError) { Retouch::Operations.append(wrong) } }
    assert_raise(TypeError) { Retouch::Operations.append(["a.png"]) }
  end

  test "labels stand on a dark band below each image of a montage" do
    images = [Tessel::Image.new(30, 20, fill: "#336699"), Tessel::Image.new(20, 10, fill: "#336699")]
    sheet = Retouch::Operations.montage(images, columns: 2, gap: 4, labels: %w[Hi l])
    assert_equal [54, 35], [sheet.width, sheet.height]
    assert_equal [images[0].bytes, images[1].bytes], [sheet.crop(0, 0, 30, 20).bytes, sheet.crop(34, 5, 20, 10).bytes]
    band = Tessel::Image.new(54, 15)
    [[0, 30], [34, 20]].each { |left, width| band.fill_rect(left, 0, width, 15, [0, 0, 0, 192]) }
    labeled = Retouch.from_image(band).text("Hi", x: 3, y: 3, size: 9).text("l", x: 37, y: 3, size: 9).to_image
    assert_equal labeled.bytes, sheet.crop(0, 20, 54, 15).bytes
    numbered = Retouch::Operations.montage(images, columns: 2, gap: 4, labels: true)
    assert_equal numbered.bytes, Retouch.montage(images, columns: 2, gap: 4, labels: true).to_image.bytes
    assert_equal numbered.bytes, Retouch::Operations.montage(images, columns: 2, gap: 4, labels: %w[0 1]).bytes
  end

  test "spritesheets place each image once, apart from the others, and leave little room" do
    random = Random.new(5)
    [0, 1, 3].each do |gap|
      images = Array.new(25) { |index| Tessel::Image.new(random.rand(1..20), random.rand(1..20), fill: [index * 10, 255 - index, 70, 255]) }
      sheet, cells = Retouch::Operations.spritesheet(images, max_width: 60, gap:, background: "#112233")
      expected = Tessel::Image.new(cells.map { |cell| cell[:x] + cell[:width] }.max, cells.map { |cell| cell[:y] + cell[:height] }.max, fill: "#112233")
      images.zip(cells) { |image, cell| expected.blit(image, cell[:x], cell[:y]) }
      assert_equal [expected.width, expected.height, expected.bytes], [sheet.width, sheet.height, sheet.bytes]
      assert_equal(images.each_with_index.map { |image, index| [index, image.width, image.height] }, cells.map { |cell| cell.values_at(:index, :width, :height) })
      assert_operator sheet.width, :<=, 60
      cells.combination(2) do |one, other|
        apart = [%i[x width], %i[y height]].any? { |place, size| [one, other].permutation.any? { |low, high| low[place] + low[size] + gap <= high[place] } }
        assert apart, [one, other].inspect
      end
      room = images.sum { |image| (image.width + gap) * (image.height + gap) }
      assert_operator sheet.width * sheet.height, :<, room * 1.35
    end
    # Four squares, and two halves of one, fill their sheet without a hole.
    squares = [*Array.new(4) { [6, 6] }, [6, 3], [6, 3], [6, 6]].map { |size| Tessel::Image.new(*size, fill: "#ffffff") }
    sheet, = Retouch::Operations.spritesheet(squares, max_width: 18)
    assert_equal [18, 12, 1], [sheet.width, sheet.height, sheet.bytes.unpack("N*").uniq.length]
    [{ max_width: 5 }, { max_width: 0 }, { gap: -1 }].each { |options| assert_raise(ArgumentError) { Retouch::Operations.spritesheet(squares, **options) } }
  end

  test "a folder as output keeps the name of each input" do
    Dir.mktmpdir do |dir|
      %w[one.png two.bmp].each { |name| sample_image.write(File.join(dir, name)) }
      folder = File.join(dir, "small")
      err = StringIO.new
      run = ->(*arguments) { Retouch::CLI.run(arguments, out: StringIO.new, err:) }
      assert_equal 0, run.call(File.join(dir, "*.*"), "resize", "1x1!", "border", "1", "-o", "#{folder}/"), err.string
      assert_equal %w[one.png two.bmp], Dir.children(folder).sort
      assert_equal 3, Tessel.read(File.join(folder, "two.bmp")).width
      assert_equal 1, run.call(File.join(dir, "one.png"), "flip", "-o", folder)
      assert_include err.string, "refusing to overwrite #{File.join(folder, "one.png")}"

      outputs = Retouch.batch([File.join(dir, "one.png")], to: File.join(dir, "other/"), &:flip)
      assert_equal [File.join(dir, "other", "one.png")], outputs
      assert_equal sample_image[0, 0], Tessel.read(outputs.first)[0, 1]

      File.write(File.join(dir, "zero.webp"), "")
      assert_equal 1, run.call(File.join(dir, "*.*"), "flip", "-o", File.join(dir, "third/"))
      assert_include err.string, "unsupported output format: .webp"
      assert_false File.exist?(File.join(dir, "third"))
    end
  end

  test "CLI protects the actual spritesheet manifest path from overwrites" do
    Dir.mktmpdir do |dir|
      first = File.join(dir, "one.png")
      second = File.join(dir, "two.png")
      output = File.join(dir, "atlas.png")
      manifest = File.join(dir, "atlas.json")
      sample_image.write(first)
      sample_image.write(second)
      File.write(manifest, "keep")
      err = StringIO.new

      assert_equal 1, Retouch::CLI.run([first, second, "spritesheet", "-o", output], out: StringIO.new, err: err)
      assert_include err.string, "refusing to overwrite #{manifest}"
      assert_equal "keep", File.read(manifest)
      assert_false File.exist?(output)
    end
  end

  test "rectangles draw thick outlines inside their size" do
    image = Retouch::Operations.rect(Tessel::Image.new(9, 8), 1, 1, 7, 6, "#ff000080", line_width: 2)
    rows = image.bytes.unpack("N*").map { |pixel| { 0 => ".", 0xff000080 => "#" }.fetch(pixel) }.each_slice(9).map(&:join)

    assert_equal [".........", ".#######.", ".#######.", ".##...##.", ".##...##.", ".#######.", ".#######.", "........."], rows
    assert_equal Retouch::Operations.rect(image, 0, 0, 4, 9, "#00ff00", fill: true).bytes, Retouch::Operations.rect(image, 0, 0, 4, 9, "#00ff00", line_width: 2).bytes
    assert_raise(ArgumentError) { Retouch::Operations.rect(image, 0, 0, 4, 9, line_width: 0) }
  end

  test "frames that change a little are resized to the same pixels as each frame alone" do
    random = Random.new(1)
    [255, 120].each do |alpha|
      image = Tessel::Image.new(40, 30, fill: "#336699")
      frames = Array.new(12) do |index|
        # Two frames stay the same, and one changes everywhere.
        next image if index == 4
        next image = Tessel::Image.new(40, 30, fill: "#996633") if index == 8

        image = image.dup.fill_rect(random.rand(38), random.rand(28), random.rand(1..9), random.rand(1..9), [random.rand(256), random.rand(256), 0, alpha])
      end
      [["resize", "17x", {}], ["resize", "61x33!", { filter: :bicubic }], ["thumbnail", "20x20^", { gravity: :south }], ["resize", "50%", { filter: "nearest" }]].each do |name, geometry, options|
        resizer = Retouch::Operations::FrameResizer.new(geometry, **options)
        alone = frames.map { |frame| Retouch.from_image(frame).public_send(name, geometry, **options).to_image }
        together = frames.map { |frame| resizer.call(frame) }
        assert_equal(alone.map { |one| [one.width, one.bytes] }, together.map { |one| [one.width, one.bytes] })
      end
    end
  end

  test "names the format of gray and of black and white files" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "scan.pbm")
      File.binwrite(path, "P4 8 1 \x0F")
      omit "needs Tessel with PBM" unless defined?(Tessel::PPM::MAGIC)
      assert_equal "PBM", Retouch.open(path).info[:format]
      File.binwrite(path, "P5 1 1 255\n\x0F")
      assert_equal "PGM", Retouch.open(path).info[:format]
    end
  end

  test "jobs edit the other files of a batch when one fails" do
    omit "needs fork" unless Process.respond_to?(:fork)

    Dir.mktmpdir do |dir|
      paths = Array.new(9) { |index| File.join(dir, "#{index}.png").tap { |path| Tessel::Image.new(2, 2, fill: [index * 20, 0, 0]).write(path) } }
      File.binwrite(paths[1], "no image")
      command = [Gem.ruby, *$LOAD_PATH.map { |path| "-I#{path}" }, File.expand_path("../exe/retouch", __dir__), *paths, "resize", "4x4", "--jobs", "2", "-o", "#{dir}/out/"]
      _output, error, status = Open3.capture3(*command)
      assert_equal 1, status.exitstatus
      assert_match(/1\.png/, error)
      reds = Dir[File.join(dir, "out/*.png")].to_h { |path| [File.basename(path, ".png").to_i, Tessel.read(path)[0, 0].first] }
      assert_equal [0, *2..8].to_h { |index| [index, index * 20] }, reds
    end
  end

  test "jobs build the same montage in several processes and report the failed image" do
    Dir.mktmpdir do |dir|
      paths = Array.new(5) do |index|
        File.join(dir, "#{index}.png").tap { |path| Tessel::Image.new(20 + index, 10, fill: [index * 50, 90, 200, 255]).write(path) }
      end
      sources = [*paths, Retouch.open(paths.first).flip, Tessel::Image.new(9, 9, fill: "#ffffff")]
      assert_equal Retouch.montage(sources, tile: "8x8").to_image.bytes, Retouch.montage(sources, tile: "8x8", jobs: 3).to_image.bytes
      assert_equal Retouch.append(sources).to_image.bytes, Retouch.append(sources, jobs: 3).to_image.bytes

      sheets = %w[1 3].map do |jobs|
        output = File.join(dir, "sheet-#{jobs}.bmp")
        assert_equal 0, Retouch::CLI.run([*paths, "montage", "--tile", "8x8", "--jobs", jobs, "-o", output], out: StringIO.new)
        File.binread(output)
      end
      assert_equal(*sheets)

      File.write(paths[2], "broken")
      error = assert_raise(Retouch::Error) { Retouch.montage(paths, jobs: 3) }
      assert_include error.message, paths[2]
      assert_raise(ArgumentError) { Retouch.montage(paths, jobs: 0) }
    end
  end

  test "verbose output shows the time that an operation takes" do
    Dir.mktmpdir do |dir|
      input, output = %w[in.png out.png].map { |name| File.join(dir, name) }
      Tessel::Image.new(400, 300, fill: "#336699").write(input)
      out = StringIO.new
      assert_equal 0, Retouch::CLI.run([input, "resize", "300x", "flip", "-o", output, "--verbose"], out:)
      assert_operator out.string[/^resize (\S+)s$/, 1].to_f, :>, 0
      small = Tessel.read(output)
      assert_equal [300, 225], [small.width, small.height]
    end
  end

  test "a thumbnail reads a JPEG photo at least twice as large as itself" do
    omit "needs Tessel 0.6" unless Tessel.respond_to?(:size)

    Dir.mktmpdir do |dir|
      path = File.join(dir, "photo.jpg")
      pixels = (0...300).flat_map { |y| (0...400).map { |x| [((x * 7) + (y * 3)) % 256, x * y % 256, (x + (y * 5)) % 256, 255] } }
      Tessel::Image.from_rgba(400, 300, pixels.flatten.pack("C*")).write(path)
      photo = Tessel.read(path, min_size: [160, 120])
      assert_equal [200, 150], [photo.width, photo.height]
      assert_equal Retouch::Operations.thumbnail(photo, "80x80").bytes, Retouch.open(path, thumbnail: "80x80").to_image.bytes
    end
  end

  test "a thumbnail of a large JPEG photo has the size and nearly the pixels of the full way" do
    omit "needs Tessel 0.6" unless Tessel.respond_to?(:size)

    Dir.mktmpdir do |dir|
      pixels = Array.new(301 * 403) { |index| [(index % 301) * 255 / 301, (index / 301) * 255 / 403, 128, 255] }
      image = Tessel::Image.from_rgba(301, 403, pixels.flatten.pack("C*"))
      image.icc_profile = "#{"\0" * 16}RGB #{"x" * 200}".b
      upright, turned = %w[upright.jpg turned.jpg].map { |name| File.join(dir, name) }
      image.write(upright, quality: 95)
      exif = "Exif\0\0MM\0*".b + [8, 1, 0x112, 3, 1, 6, 0].pack("NnnnNnn")
      File.binwrite(turned, File.binread(upright).sub("\xFF\xD8".b) { "\xFF\xD8\xFF\xE1".b + [exif.bytesize + 2].pack("n") + exif })

      photos = [upright, turned].to_h { |path| [path, Retouch.open(path)] }
      photos.keys.product(["40x", "x33", "50x20", "50x20^", "50x20!", "9%", "20%", "900x>", "70x>"]).each do |path, geometry|
        full = photos[path].thumbnail(geometry).to_image
        fast = Retouch.open(path, thumbnail: geometry).to_image
        assert_equal [full.width, full.height], [fast.width, fast.height], "#{path} #{geometry}"
        assert_operator full.bytes.bytes.zip(fast.bytes.bytes).map { |a, b| (a - b).abs }.max, :<=, 6, "#{path} #{geometry}"
        assert_equal image.icc_profile, fast.icc_profile
      end

      output = File.join(dir, "out.png")
      assert_equal 0, Retouch::CLI.run([turned, "thumbnail", "40x", "flip", "-o", output, "--verbose"], out: (out = StringIO.new))
      assert_match(/^thumbnail .*\nflip /, out.string)
      assert_equal Retouch.open(turned, thumbnail: "40x").flip.to_image.bytes, Tessel.read(output).bytes
      [upright, turned].product(["40x", "50x20^", "20%"]).each do |path, geometry|
        assert_equal 0, Retouch::CLI.run([path, "resize", geometry, "--gravity", "south", "-o", output, "--force", "--quiet"], out: StringIO.new)
        full = photos[path].resize(geometry, gravity: :south).to_image
        small = Tessel.read(output)
        assert_equal [full.width, full.height, full.icc_profile], [small.width, small.height, small.icc_profile]
        assert_operator full.bytes.bytes.zip(small.bytes.bytes).map { |a, b| (a - b).abs }.max, :<=, 6, "#{path} #{geometry}"
      end
      sheet = Retouch.montage([upright, turned], tile: "20%", cols: 1).to_image
      assert_equal [81, 141], [sheet.width, sheet.height]

      File.binwrite(output, "\xFF\xD8\xFF".b)
      assert_equal 1, Retouch::CLI.run([output, "thumbnail", "40x", "-o", File.join(dir, "no.png")], out:, err: StringIO.new)
    end
  end

  test "montage and append take paths, globs, pipelines, and images" do
    Dir.mktmpdir do |dir|
      { "b" => [40, 20], "a" => [20, 40] }.each { |name, (width, height)| Tessel::Image.new(width, height, fill: "#ff0000").write(File.join(dir, "#{name}.png")) }
      wide = File.join(dir, "b.png")
      green = Tessel::Image.new(10, 10, fill: "#00ff00")

      sheet = Retouch.montage(File.join(dir, "*.png"), cols: 2, tile: "10x10", gap: 1).to_image
      assert_equal [16, 10], [sheet.width, sheet.height]
      assert_equal [[255, 0, 0, 255], [0, 0, 0, 0]], [sheet[0, 0], sheet[6, 0]]

      row = Retouch.append([wide, green, Retouch.open(wide).resize("20x")], direction: :horizontal).flop.to_image
      assert_equal [70, 20], [row.width, row.height]
      assert_equal [0, 255, 0, 255], row[25, 10]
      assert_raise(Retouch::Error) { Retouch.append(File.join(dir, "*.bmp")) }

      out = StringIO.new
      output = File.join(dir, "sheet.png")
      assert_equal 0, Retouch::CLI.run([wide, wide, "montage", "--cols", "1", "--tile", "20x", "-o", output], out:)
      stacked = Tessel.read(output)
      assert_equal [20, 20], [stacked.width, stacked.height]
    end
  end

  test "translucent outlines and arrows blend each pixel once" do
    color = "#ff000080"
    outline = Retouch::Operations.rect(Tessel::Image.new(5, 4), 0, 0, 5, 4, color)
    assert_equal [[255, 0, 0, 128], [0, 0, 0, 0]], outline.bytes.unpack("C*").each_slice(4).uniq
    [[5, 1], [1, 4], [1, 1]].each do |width, height|
      line = Retouch::Operations.rect(Tessel::Image.new(5, 4), 0, 0, width, height, color)
      assert_equal width * height, line.bytes.unpack("C*").each_slice(4).count([255, 0, 0, 128])
    end

    arrow = Retouch::Operations.arrow(Tessel::Image.new(20, 20), 3, 10, 15, 10, color, width: 3, head: 5)
    pixels = arrow.bytes.unpack("C*").each_slice(4)
    assert_equal [[255, 0, 0]], pixels.reject { |pixel| pixel[3].zero? }.map { |pixel| pixel.first(3) }.uniq
    assert_equal [128, 128], [pixels.map(&:last).max, arrow[9, 10][3]]
  end

  test "arrows have smooth edges, a head that fits their width, and no head for a line" do
    draw = ->(*points, **options) { Retouch::Operations.arrow(Tessel::Image.new(80, 60), *points, "#ffffff", **options) }
    covered = ->(image) { image.bytes.unpack("C*").each_slice(4).sum { |pixel| pixel[3] } / 255.0 }

    line = draw.call(10, 10, 70, 50, width: 5, head: 0)
    # The area of a stroke with round ends.
    assert_in_delta((5 * Math.hypot(60, 40)) + (Math::PI * 2.5 * 2.5), covered.call(line), 3)
    assert_operator line.bytes.unpack("C*").each_slice(4).map(&:last).uniq.length, :>, 3

    arrow = draw.call(10, 30, 70, 30, width: 5)
    rows = (0...60).select { |y| (0...80).any? { |x| arrow[x, y][3].positive? } }
    assert_equal rows, rows.map { |y| 60 - y }.reverse
    assert_operator rows.length, :>, 20
    assert_equal draw.call(-20, 30, 100, 30, head: 0).bytes, draw.call(-900, 30, 900, 30, head: 0).bytes
  end

  test "input files whose names contain glob or template characters are used as they are" do
    Dir.mktmpdir do |dir|
      inputs = ["shot[1].png", "a{b}.png"].map { |name| File.join(dir, name).tap { |path| sample_image.write(path) } }
      err = StringIO.new

      assert_equal 0, Retouch::CLI.run([inputs.first, "flop", "-o", File.join(dir, "single.png")], out: StringIO.new, err:), err.string
      outputs = Retouch.batch(inputs, to: File.join(dir, "out", "{name}.png"), &:flop)
      assert_equal(["a{b}.png", "shot[1].png"], outputs.map { |path| File.basename(path) })
      assert_true(outputs.all? { |path| File.file?(path) })
      assert_equal 0, Retouch::CLI.run([*inputs, "flop", "-o", File.join(dir, "cli", "{name}.png")], out: StringIO.new, err:), err.string
      assert_equal ["a{b}.png", "shot[1].png"], Dir.children(File.join(dir, "cli")).sort
    end
  end

  test "saved files keep their metadata without the detected input format" do
    Dir.mktmpdir do |dir|
      source = File.join(dir, "source.bmp")
      output = File.join(dir, "output.png")
      sample_image.write(source)
      pipeline = Retouch.open(source)
      pipeline.save(output)
      assert_empty Tessel.read(output).metadata
      assert_equal "BMP", pipeline.info[:format]

      Retouch.from_image(Tessel::Image.new(1, 1, metadata: { "Author" => "me" })).save(output)
      assert_equal({ "Author" => "me" }, Tessel.read(output).metadata)
    end
  end

  test "opening an empty file reports an unsupported format" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "empty.png")
      File.binwrite(path, "")
      error = assert_raise(Retouch::Error) { Retouch.open(path) }
      assert_include error.message, path
    end
  end

  test "spritesheets do not need room for a gap after the last column" do
    images = [Tessel::Image.new(8, 2, fill: "#ff0000"), Tessel::Image.new(3, 1, fill: "#00ff00"), Tessel::Image.new(3, 1, fill: "#0000ff")]
    sheet, cells = Retouch::Operations.spritesheet(images, max_width: 8, gap: 2)
    assert_equal [8, 5], [sheet.width, sheet.height]
    assert_equal([[0, 0], [0, 4], [5, 4]], cells.map { |cell| [cell[:x], cell[:y]] })
  end

  test "blur and pixelate can be limited to a region" do
    image = Tessel::Image.new(8, 6)
    48.times { |i| image[i % 8, i / 8] = [i * 5, 255 - (i * 5), i.odd? ? 255 : 0, 255] }
    [[:pixelate, 3], [:blur, 1]].each do |operation, amount|
      result = Retouch::Operations.public_send(operation, image, amount, region: "4x3+2+1")
      expected = image.dup.blit(Retouch::Operations.public_send(operation, image.crop(2, 1, 4, 3), amount), 2, 1, blend: :copy)
      assert_equal expected.bytes, result.bytes
      assert_not_equal image.bytes, result.bytes

      clipped = Retouch::Operations.public_send(operation, image, amount, region: "50%x50%-2-1")
      corner = Retouch::Operations.public_send(operation, image.crop(0, 0, 2, 2), amount)
      assert_equal image.dup.blit(corner, 0, 0, blend: :copy).bytes, clipped.bytes
      assert_equal image.bytes, Retouch::Operations.public_send(operation, image, amount, region: "4x3+90+0").bytes
    end
    assert_raise(ArgumentError) { Retouch::Operations.blur(image, 1, region: "4x") }
    assert_raise(ArgumentError) { Retouch::Operations.pixelate(image, 0, region: "4x3+90+0") }

    Dir.mktmpdir do |dir|
      input = File.join(dir, "input.png")
      output = File.join(dir, "output.png")
      image.write(input)
      assert_equal 0, Retouch::CLI.run([input, "pixelate", "3", "--region", "4x3+2+1", "-o", output], out: StringIO.new, err: StringIO.new)
      assert_equal Retouch::Operations.pixelate(image, 3, region: "4x3+2+1").bytes, Tessel.read(output).bytes
    end
  end

  test "spotlight darkens everything outside of its regions" do
    image = Tessel::Image.new(8, 6, fill: [200, 100, 50, 255])
    image[7, 5] = [200, 100, 50, 0]
    result = Retouch::Operations.spotlight(image, "2x2+1+1", "50%x9+6-1", amount: 0.5)

    lit = [*0...6].product([*0...8]).select { |y, x| result[x, y] == [200, 100, 50, 255] }.map(&:reverse)
    assert_equal ([1, 2].product([1, 2]) + [6, 7].product([*0..4]) + [[6, 5]]).sort, lit.sort
    assert_equal [[100, 50, 25, 255], [200, 100, 50, 0]], [result[0, 0], result[7, 5]]
    assert_equal [255, 255, 255, 255], Retouch::Operations.spotlight(image, "1x1+0+0", color: "#ffffff", amount: 1)[3, 3]
    assert_equal [80, 40, 20, 255], Retouch::Operations.spotlight(image, "1x1+90+0")[0, 0]
    assert_raise(ArgumentError) { Retouch::Operations.spotlight(image) }
    assert_raise(ArgumentError) { Retouch::Operations.spotlight(image, "2x") }
    assert_raise(ArgumentError) { Retouch::Operations.spotlight(image, "2x2+1+1", amount: 2) }
  end

  test "round clears the corners and keeps the edges" do
    color = [10, 20, 30, 200]
    image = Tessel::Image.new(21, 15, fill: color, metadata: { "Title" => "window" })
    rounded = Retouch.from_image(image).round(5).to_image

    [[0, 0], [20, 0], [0, 14], [20, 14]].each { |x, y| assert_equal [0, 0, 0, 0], rounded[x, y] }
    [[5, 0], [15, 14], [0, 5], [20, 9], [10, 7], [3, 3]].each { |x, y| assert_equal color, rounded[x, y] }
    assert_equal rounded.bytes, Retouch.from_image(rounded).flop.flip.to_image.bytes
    assert_equal({ "Title" => "window" }, rounded.metadata)
    soft = rounded.bytes.unpack("C*").each_slice(4).select { |pixel| pixel[3].between?(1, 199) }
    assert_equal [[10, 20, 30]], soft.map { |pixel| pixel.first(3) }.uniq

    circle = Retouch::Operations.round(Tessel::Image.new(41, 41, fill: "#ffffff"), 500)
    coverage = circle.bytes.unpack("x3C" * (41 * 41)).sum / 255.0
    assert_in_delta Math::PI * 20.5 * 20.5, coverage, 5
    assert_equal [255, 255, 255, 255], circle[20, 0]
    assert_raise(ArgumentError) { Retouch::Operations.round(image, 0) }
  end

  test "background fills transparent parts with a color or a gradient" do
    image = Tessel::Image.new(4, 2)
    image[1, 0] = [10, 20, 30, 255]
    image[2, 0] = [255, 255, 255, 51]
    reds = ->(result) { [0, 1].map { |y| Array.new(4) { |x| result[x, y][0] } } }

    plain = Retouch.from_image(image).background("#ff0000").to_image
    assert_equal [[255, 0, 0, 255], [10, 20, 30, 255], [255, 51, 51, 255]], Array.new(3) { |x| plain[x, 0] }

    image = Tessel::Image.new(4, 2)
    gradient = ->(**options) { reds.call(Retouch.from_image(image).background("#000000", "#c80000", **options).to_image) }
    assert_equal [[50] * 4, [150] * 4], gradient.call
    assert_equal gradient.call.reverse, gradient.call(angle: 0)
    assert_equal [[25, 75, 125, 175]] * 2, gradient.call(angle: 90)
    assert_equal gradient.call(angle: 90).map(&:reverse), gradient.call(angle: -90)
    diagonal = gradient.call(angle: 135)
    assert_equal diagonal[0].drop(1), diagonal[1].take(3)
    assert_equal 200, diagonal[0][0] + diagonal[1][3]
    assert_raise(ArgumentError) { gradient.call(angle: Float::NAN) }
  end

  test "shadow puts a blurred, tinted copy of the shape behind the image" do
    image = Tessel::Image.new(12, 9, fill: "#ffffff", metadata: { "Title" => "window" })
    image.fill_rect(4, 0, 3, 5, [0, 0, 0, 0])
    image[2, 7] = [255, 255, 255, 90]
    black = Tessel::Image.from_rgba(12, 9, image.bytes.unpack("x3C" * 108).flat_map { |alpha| [0, 0, 0, alpha] }.pack("C*"))
    blurred = Retouch.from_image(black).pad(6).blur(2).to_image

    result = Retouch.from_image(image).shadow(2, color: "#ff0000", x: 40, y: 0).to_image
    assert_equal [40 + 12 + 6, 9 + 12], [result.width, result.height]
    assert_equal image.bytes, result.crop(0, 6, 12, 9).bytes
    assert_equal({ "Title" => "window" }, result.metadata)
    shadow = result.crop(34, 0, 24, 21)
    shadow.bytes.unpack("x3C" * (24 * 21)).zip(blurred.bytes.unpack("x3C" * (24 * 21))) { |actual, expected| assert_in_delta expected, actual, 1 }
    assert_equal [255, 0, 0], shadow[12, 10].first(3)
  end

  test "shadow falls half of sigma below the image unless it is placed" do
    image = Tessel::Image.new(10, 10, fill: "#ffffff")
    default = Retouch.from_image(image).shadow(4).to_image
    assert_equal [34, 34], [default.width, default.height]
    assert_equal image.bytes, default.crop(12, 10, 10, 10).bytes
    assert_operator default[17, 21][3], :>, default[17, 8][3]
    assert_equal default.bytes, Retouch.from_image(image).shadow(4, x: 0, y: 2, color: "#00000080").to_image.bytes

    above = Retouch.from_image(image).shadow(1, x: -5, y: -20).to_image
    assert_equal [18, 33], [above.width, above.height]
    assert_equal image.bytes, above.crop(8, 23, 10, 10).bytes
    [0, -1, Float::NAN, 101].each { |sigma| assert_raise(ArgumentError) { Retouch::Operations.shadow(image, sigma) } }
  end

  test "operation help names the options for backgrounds, colors, and dithering" do
    help = ->(operation) { StringIO.new.tap { |out| Retouch::CLI.run([operation, "--help"], out:, err: StringIO.new) }.string }
    assert_include help.call("append"), "--background COLOR"
    assert_include help.call("spritesheet"), "--background COLOR"
    assert_include help.call("animate"), "--colors 2..256"
    %w[--x --color --padding].each { |option| assert_include help.call("text"), option }
  end

  test "CLI rounds corners, adds a shadow, and flattens them onto a color" do
    Dir.mktmpdir do |dir|
      input = File.join(dir, "window.png")
      output = File.join(dir, "framed.png")
      Tessel::Image.new(40, 30, fill: "#ffffff").write(input)
      err = StringIO.new
      assert_equal 0, Retouch::CLI.run([input, "round", "6", "shadow", "2", "--y", "-3", "--color", "#00000060", "pad", "4", "--color", "#336699", "-o", output], out: StringIO.new, err:), err.string
      framed = Tessel.read(output)
      assert_equal [40 + 12 + 8, 30 + 12 + 8], [framed.width, framed.height]
      assert_equal [0x33, 0x66, 0x99, 255], framed[0, 0]
      assert_equal [[255] * 4], framed.crop(20, 13, 20, 30).bytes.unpack("C*").each_slice(4).to_a.uniq
      assert_equal [255], framed.bytes.unpack("x3C" * (framed.width * framed.height)).uniq
    end
  end

  test "transparent clears a color and, with fuzz, similar colors" do
    image = Tessel::Image.new(3, 1, fill: "#ffffff")
    image[1, 0] = [250, 255, 252, 255]
    image[2, 0] = [20, 30, 40, 255]
    rows = ->(result) { result.bytes.bytes.each_slice(4).to_a }

    assert_equal [[0, 0, 0, 0], [250, 255, 252, 255], [20, 30, 40, 255]], rows.call(Retouch::Operations.transparent(image, "#ffffff"))
    assert_equal [[0, 0, 0, 0], [0, 0, 0, 0], [20, 30, 40, 255]], rows.call(Retouch.from_image(image).transparent("#ffffff", fuzz: 5).to_image)
    assert_raise(ArgumentError) { Retouch::Operations.transparent(image, "#ffffff", fuzz: 256) }
  end

  test "optimized files keep every pixel in fewer bytes" do
    few = Tessel::Image.new(64, 64, fill: "#336699")
    few.fill_rect(8, 8, 20, 20, "#ffffff80")
    random = Random.new(1)
    many, soft = [[255], [255, 80]].map do |alphas|
      Tessel::Image.from_rgba(64, 64, Array.new(4096) { [random.rand(256), random.rand(256), random.rand(256), alphas.sample(random:)] }.flatten.pack("C*"))
    end
    palette = Gem::Version.new(Tessel::VERSION) >= Gem::Version.new("0.3.0") ? 3 : 6
    Dir.mktmpdir do |dir|
      { "few" => [few, palette], "many" => [many, 2], "soft" => [soft, 6] }.each do |name, (image, color_type)|
        plain, small = %w[plain small].map { |folder| File.join(dir, folder, "#{name}.png") }
        [plain, small].each { |path| FileUtils.mkdir_p(File.dirname(path)) }
        Retouch.from_image(image).save(plain)
        assert_equal 0, Retouch::CLI.run([plain, "contrast", "1", "--optimize", "-o", small], out: StringIO.new)
        assert_equal color_type, File.binread(small).getbyte(25)
        assert_equal image.bytes, Tessel.read(small).bytes
        assert_operator File.size(small), color_type == 6 ? :<= : :<, File.size(plain)
      end
      Retouch.batch(File.join(dir, "plain/*.png"), to: File.join(dir, "batch/"), optimize: true) { |image| image }
      assert_equal File.size(File.join(dir, "small/few.png")), File.size(File.join(dir, "batch/few.png"))
    end
  end

  test "optional integrations fail with actionable errors" do
    begin
      require "flipbook"
    rescue LoadError
      assert_raise(Retouch::Error) { Retouch::Operations.animate([sample_image, sample_image], "unused.gif") }
      assert_raise(Retouch::Error) { Retouch.open_gif("unused.gif") }
    end
    begin
      require "glyphic"
    rescue LoadError
      assert_raise(Retouch::Error) { Retouch.from_image(sample_image).text("A").to_image }
    end
  end

  private

  def pixels(*colors)
    Tessel::Image.from_rgba(colors.length, 1, colors.flatten.pack("C*"))
  end

  def colors(image)
    image.bytes.bytes.each_slice(4).to_a
  end

  def sample_image
    @sample_image ||= Tessel::Image.new(2, 2).tap do |image|
      image[0, 0] = [255, 0, 0, 255]
      image[1, 0] = [0, 255, 0, 255]
      image[0, 1] = [0, 0, 255, 255]
      image[1, 1] = [255, 255, 255, 0]
    end
  end
end
