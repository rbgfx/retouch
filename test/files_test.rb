# frozen_string_literal: true

require_relative "test_helper"
require "flipbook"
require "json"
require "pathname"
require "stringio"
require "tmpdir"

# Files that Retouch and its command read and write.
class FilesTest < Test::Unit::TestCase
  def in_folder
    Dir.mktmpdir { |dir| yield File.realpath(dir) }
  end

  def noise(width, height, seed = 1)
    Tessel::Image.from_rgba(width, height, Random.new(seed).bytes(width * height * 4).unpack("N*").map { |pixel| pixel | 255 }.pack("N*"))
  end

  def command(*arguments, input: "")
    out = StringIO.new
    err = StringIO.new
    [Retouch::CLI.run(arguments, out:, err:, input: StringIO.new(input)), out.string, err.string]
  end

  def picture(folder, name, image = noise(6, 4))
    File.join(folder, name).tap { |path| image.write(path) }
  end

  def pids(folder) = Dir[File.join(folder, "*.pid")].map { |path| File.read(path) }

  test "the format of a file comes from its first bytes" do
    in_folder do |dir|
      image = noise(5, 3)
      files = { "PNG" => Tessel::PNG.encode(image) }
      { "a.bmp" => "BMP", "a.jpg" => "JPEG", "a.ppm" => "PPM" }.each { |name, format| files[format] = File.binread(picture(dir, name, image)) }
      files = files.to_a
      files.push(["PBM", "P1\n2 1\n1 0\n"], ["PGM", "P2\n2 1\n255\n0 9\n"], ["PPM", "P3\n1 1\n255\n0 9 1\n"], ["PBM", "P4\n8 1\n\x0F"], ["PGM", "P5\n1 1\n255\n\x0F"]) if defined?(Tessel::PPM::MAGIC)
      files.each do |format, bytes|
        path = File.join(dir, "file")
        File.binwrite(path, bytes)
        assert_equal format, Retouch::ImageIO.read(path).metadata["format"]
      end
      assert_equal([5, 3, image.bytes], Retouch::ImageIO.read(File.join(dir, "a.ppm")).then { |read| [read.width, read.height, read.bytes] })
      assert_equal "P6", File.binread(Retouch::ImageIO.write(image, File.join(dir, "b.pnm")), 2)
    end
  end

  test "a format that cannot be written is named before anything is written" do
    in_folder do |dir|
      ["a.webp", "a.TIFF", "a"].each do |name|
        path = File.join(dir, name)
        error = assert_raise(Retouch::Error) { Retouch::ImageIO.write(noise(2, 2), path) }
        named = File.extname(name).empty? ? "(no extension)" : File.extname(name).downcase
        assert_equal "unsupported output format: #{named} (use .png, .jpg, .ppm, .bmp, or .ico)", error.message
        assert_path_not_exist path
      end
    end
  end

  test "labels show the names of the files" do
    in_folder do |dir|
      inputs = %w[one two].map { |name| picture(dir, "#{name}.png", noise(50, 20)) }
      expected = Retouch::Operations.montage(inputs.map { |path| Tessel.read(path) }, labels: %w[one.png two.png]).bytes
      assert_equal expected, Retouch.montage(inputs, labels: true).to_image.bytes
      assert_not_equal expected, Retouch.montage(inputs.map { |path| Tessel.read(path) }, labels: true).to_image.bytes
    end
  end

  test "files have the quality and level that the options tell" do
    in_folder do |dir|
      image = noise(40, 30).tap { |photo| photo.fill_rect(0, 0, 40, 15, "#336699") }
      written = ->(name, **options) { File.binread(Retouch::ImageIO.write(image, File.join(dir, name), **options)) }
      direct = lambda do |name, **options|
        path = File.join(dir, "direct#{File.extname(name)}")
        image.write(path, **options)
        File.binread(path)
      end
      assert_equal direct.call("a.jpg", quality: 90), written.call("a.jpg")
      assert_equal direct.call("a.jpg", quality: 30), written.call("a.jpg", quality: "30")
      assert_equal direct.call("a.png", level: 6), written.call("a.png")
      assert_equal direct.call("a.png", level: 0), written.call("a.png", level: "0")
      assert_not_equal written.call("a.ico", level: 0).bytesize, written.call("a.ico").bytesize

      input = picture(dir, "in.png", image)
      { "x.jpg" => [%w[--quality 30], { quality: 30 }], "y.jpg" => [[], { quality: 90 }], "x.png" => [%w[--level 0], { level: 0 }], "y.png" => [[], { level: 6 }] }.each do |name, (options, same)|
        assert_equal 0, command(input, "-o", File.join(dir, name), *options).first
        assert_equal direct.call(name, **same), File.binread(File.join(dir, name)), name
      end
      [1, 100].each { |quality| assert_equal 0, command(input, "-o", File.join(dir, "q#{quality}.jpg"), "--quality", quality.to_s).first }
      assert_equal [2, "", "retouch: JPEG quality must be between 1 and 100\n"], command(input, "-o", File.join(dir, "q0.jpg"), "--quality", "0")
    end
  end

  test "a photo of any orientation becomes a thumbnail" do
    omit "needs Tessel 0.6" unless Tessel.respond_to?(:size)

    in_folder do |dir|
      image = Tessel::Image.new(160, 80)
      4.times { |index| image.fill_rect((index % 2) * 80, (index / 2) * 40, 80, 40, [index * 80, 255 - (index * 80), 100, 255]) }
      plain = File.binread(picture(dir, "plain.jpg", image))
      (1..8).each do |orientation|
        exif = "Exif\0\0MM\0*".b + [8, 1, 0x112, 3, 1, orientation, 0].pack("NnnnNnn")
        path = File.join(dir, "#{orientation}.jpg")
        File.binwrite(path, plain.sub("\xFF\xD8".b) { "\xFF\xD8\xFF\xE1".b + [exif.bytesize + 2].pack("n") + exif })
        ["16x", "x16", "10x20!", "25%"].each do |geometry|
          full = Retouch.open(path).thumbnail(geometry).to_image
          fast = Retouch.open(path, thumbnail: geometry).to_image
          assert_equal [full.width, full.height], [fast.width, fast.height], "#{orientation} #{geometry}"
          [[1, 1], [full.width - 2, 1], [1, full.height - 2]].each { |x, y| full[x, y].zip(fast[x, y]) { |one, other| assert_in_delta one, other, 8, "#{orientation} #{geometry}" } }
        end
      end
      # Without smoothing, each pixel is one of the whole photo.
      grain = picture(dir, "grain.jpg", noise(120, 90))
      assert_equal Retouch.open(grain).resize("15x", filter: :nearest).to_image.bytes, Retouch::ImageIO.thumbnail(grain, "15x", operation: :resize, filter: :nearest).bytes
    end
  end

  test "paths name their outputs" do
    path = "/photos/trip.old/IMG_1.jpeg"
    { "{dir}/{name}-s.{ext}" => "/photos/trip.old/IMG_1-s.jpeg", "{index}.png" => "7.png", "{index:3}.png" => "007.png", "x.png" => "x.png" }.each do |template, output|
      assert_equal output, Retouch::Batch.output_path(template, path, 7)
    end
    assert_equal "unknown output template token in {nmae}.png", assert_raise(ArgumentError) { Retouch::Batch.output_path("{nmae}.png", path, 0) }.message

    in_folder do |dir|
      names = %w[a2.png a10.PNG b.jpg b.JPEG c.ppm d.bmp]
      [*names, "e.gif", "png", ".f.png", "g.png.txt"].each { |name| File.write(File.join(dir, name), "") }
      assert_equal %w[a10.PNG a2.png b.JPEG b.jpg c.ppm d.bmp].sort, Retouch::Batch.files(dir).map { |file| File.basename(file) }.sort
      assert_equal(%w[a2.png a10.PNG], Retouch::Batch.expand([File.join(dir, "a10.PNG"), File.join(dir, "a2.png")]).map { |file| File.basename(file) })
      { "a?.png" => 1, "*.txt" => 1, "{b,c}.*" => 3, "[cd].*" => 2 }.each { |glob, count| assert_equal count, Retouch::Batch.files(File.join(dir, glob)).length, glob }
      assert_equal %w[5.png 40.png a.png], Retouch::Batch.expand(%w[a.png 40.png 5.png])
      assert_equal ["a.png"], Retouch::Batch.files(Pathname("a.png"))
      strange = picture(dir, "x[1]*.png")
      assert_equal [strange], Retouch::Batch.files(strange)
    end
  end

  test "batch checks everything before it writes the first file" do
    in_folder do |dir|
      paths = %w[a.png b.png].each_with_index.map { |name, index| picture(dir, name, noise(3, 2, index)) }
      to = File.join(dir, "out", "{name}.png")
      fails = lambda do |error, message, inputs = paths, **options|
        assert_equal message, assert_raise(error) { Retouch.batch(inputs, to:, **options, &:flip) }.message
        assert_false File.exist?(File.join(dir, "out"))
      end
      fails.call(Retouch::Error, "no input files matched", [])
      fails.call(Retouch::Error, "no input files matched", File.join(dir, "*.bmp"))
      fails.call(Retouch::Error, "input file does not exist: #{dir}/c.png", [*paths, File.join(dir, "c.png")])
      fails.call(ArgumentError, "jobs must be positive", jobs: 0)
      fails.call(Retouch::Error, "output template produces duplicate paths", to: File.join(dir, "out", "x.png"))
      assert_equal [0, "#{dir}/out/a.png\n#{dir}/out/b.png\n", ""], command(*paths, "flip", "-o", to, "--dry-run")
      assert_false File.exist?(File.join(dir, "out"))
      assert_equal "a transformation block is required", assert_raise(ArgumentError) { Retouch.batch(paths, to:) }.message
      assert_equal "batch block must return a Retouch::Pipeline", assert_raise(TypeError) { Retouch.batch(paths, to:, &:to_image) }.message

      outputs = Retouch.batch(paths.reverse, to:, jobs: "2", &:flip)
      assert_equal %w[a b].map { |name| "#{dir}/out/#{name}.png" }, outputs
      outputs.zip(paths) { |output, path| assert_equal Tessel.read(path).flip_vertical.bytes, Tessel.read(output).bytes }
      message = "refusing to overwrite #{outputs[0]}; use --force, or force: true in Ruby"
      assert_equal message, assert_raise(Retouch::Error) { Retouch.batch(paths, to:, &:flip) }.message
      assert_equal outputs, Retouch.batch(paths, to:, force: true, &:grayscale)
      assert_equal Retouch.open(paths[0]).grayscale.to_image.bytes, Tessel.read(outputs[0]).bytes

      # A batch without jobs stays in this process.
      seen = []
      Retouch.batch(paths, to:, force: true) { |pipeline| pipeline.tap { seen << Process.pid } }
      assert_equal [Process.pid] * 2, seen
    end
  end

  test "jobs share the work between as many processes" do
    omit "needs fork" unless Process.respond_to?(:fork)

    in_folder do |dir|
      paths = Array.new(6) { |index| picture(dir, "#{index}.png", noise(3, 2, index)) }
      note = ->(name) { File.write(File.join(dir, "#{name}.pid"), Process.pid.to_s) }
      Retouch::Batch.run(paths, to: File.join(dir, "out/"), jobs: 3) do |input, output|
        note.call(File.basename(input))
        sleep 0.05
        FileUtils.cp(input, output)
      end
      assert_equal [6, false], [pids(dir).length, pids(dir).include?(Process.pid.to_s)]
      assert_operator pids(dir).uniq.length, :<=, 3
      assert_equal(paths.map { |path| File.binread(path) }, paths.map { |path| File.binread(path.sub(dir, "#{dir}/out")) })

      images = Retouch::Batch.load_images([5, 3, 4, 1, 2], jobs: "2") do |number|
        note.call("load#{number}")
        noise(number, 2, number)
      end
      assert_equal([5, 3, 4, 1, 2].map { |number| [number, 2, noise(number, 2, number).bytes] }, images.map { |image| [image.width, image.height, image.bytes] })
      loaders = [5, 3, 4, 1, 2].map { |number| File.read(File.join(dir, "load#{number}.pid")) }
      assert_equal [2, loaders[0], loaders[1], loaders[0]], [loaders.uniq.length, loaders[2], loaders[3], loaders[4]]
      assert_not_include loaders, Process.pid.to_s

      errors = [NotImplementedError, StandardError].map do |error|
        assert_raise(Retouch::Error) { Retouch::Batch.run(paths, to: File.join(dir, "failed/"), jobs: 2) { raise error, "expected in this test" } }.message
      end
      assert_equal ["one or more batch jobs failed"] * 2, errors

      # This process loads what the others could not finish.
      main = Process.pid
      images = Retouch::Batch.load_images([1, 2, 3], jobs: 2) { |number| Process.pid == main ? noise(number, 2, number) : exit!(0) }
      assert_equal [1, 2, 3], images.map(&:width)
      seen = []
      Retouch::Batch.load_images([1, 2], jobs: 1) { |number| noise(number, 2).tap { seen << number } }
      assert_equal [1, 2], seen
      assert_equal "no input files matched", assert_raise(Retouch::Error) { Retouch::Batch.load_images([]) }.message
    end
  end

  test "the command runs several operations in their order" do
    in_folder do |dir|
      input = picture(dir, "in.png", noise(12, 8))
      output = File.join(dir, "new", "folder", "out.png")
      steps = [%w[resize 6x4! --filter nearest], %w[border 1 #ff0000], %w[pad 2 --color #00ff00], %w[rect 1 1 4 4 --line-width 1], %w[flop]]
      assert_equal [0, "#{output}\n", ""], command(input, *steps.flatten, "-o", output)
      expected = Retouch.open(input).resize("6x4!", filter: :nearest).border(1, "#ff0000").pad(2, color: "#00ff00").rect(1, 1, 4, 4, "#ffffff", line_width: 1).flop
      assert_equal expected.to_image.bytes, Tessel.read(output).bytes

      assert_equal [0, "", ""], command(input, "flip", "-o", output, "--force", "--quiet")
      assert_equal [2, "", "retouch: unknown option: --shiny\nRun 'retouch --help' for usage.\n"], command("--shiny", input, "flip", "-o", output)
      assert_equal [1, "", "retouch: input file does not exist: photo\n"], command("photo", "flip", "-o", File.join(dir, "x.png"))
      assert_equal [2, "", "retouch: missing argument: x3\n"], command(input, "perspective", "1", "1", "2", "2", "-o", output)
      assert_equal 0, command(input, "-o", File.join(dir, "nine.png"), "--level", "9").first
      assert_equal [1, "", "retouch: refusing to overwrite #{output}; use --force\n"], command(input, "flip", "-o", output)
      assert_equal [0, "retouch #{input} flip blur -o #{output}\n", ""], command(input, "flip", "blur", "1", "-o", output, "--dry-run")
      assert_equal [1, "", "retouch: input file does not exist: #{dir}/no.png\n"], command(File.join(dir, "no.png"), "flip", "-o", File.join(dir, "x.png"))
      status, out, err = command(File.join(dir, "no.png"), "flip", "-o", File.join(dir, "x.png"), "--verbose")
      assert_equal [1, "", 2], [status, out, err.lines.length]
      assert_match(/cli\.rb:\d+/, err.lines.last)

      status, out, = command(input, "resize", "6x", "flip", "blur", "1", "-o", output, "--force", "--verbose")
      assert_equal [0, %w[resize flip blur], "#{output}\n"], [status, out.lines.first(3).map { |line| line[/\A(\w+) \d{1,2}\.\d{3}s$/, 1] }, out.lines.last]
      assert_equal [0, "", ""], command(input, "flip", "-o", "-", "--dry-run")
      assert_equal Retouch.open(input).resize("6x").flip.blur(1).to_image.bytes, Tessel.read(output).bytes
    end
  end

  test "the command has the default colors and values of the operations" do
    in_folder do |dir|
      input = picture(dir, "in.png", noise(40, 40))
      output = File.join(dir, "out.png")
      {
        %w[border 2] => [:border, 2, "#000000"], %w[rect 1 2 9 8] => [:rect, 1, 2, 9, 8, "#ffffff"], %w[ellipse 1 2 9 8 #ff0000 --fill] => [:ellipse, 1, 2, 9, 8, "#ff0000", { fill: true }],
        %w[arrow 1 2 30 30] => [:arrow, 1, 2, 30, 30, "#ffffff"], %w[badge 7 20 20] => [:badge, "7", 20, 20, "#e11d48"], %w[threshold] => [:threshold], %w[threshold 90] => [:threshold, 90],
        %w[colorblind] => [:colorblind], %w[colorblind tritanopia] => [:colorblind, "tritanopia"], %w[background #ff0000] => [:background, "#ff0000"],
        %w[background #ff0000 #0000ff --angle 90] => [:background, "#ff0000", "#0000ff", { angle: 90 }], %w[spotlight 9x9+1+1 9x9+20+20 --amount 0.3] => [:spotlight, "9x9+1+1", "9x9+20+20", { amount: 0.3 }],
        %w[text Hi --at south-east --no-antialias] => [:text, "Hi", { at: :south_east, antialias: false }], %w[crop 9x9 --gravity north-east] => [:crop, "9x9", { gravity: :north_east }],
        %w[extend 50 60 --gravity south] => [:extend, 50, 60, { gravity: :south }], %w[quantize --colors 4 --dither none] => [:quantize, { colors: 4, dither: :none }]
      }.each do |arguments, (name, *values)|
        options = values.last.is_a?(Hash) ? values.pop : {}
        assert_equal 0, command(input, *arguments, "-o", output, "--force").first, arguments.inspect
        assert_equal Retouch.open(input).public_send(name, *values, **options).to_image.bytes, Tessel.read(output).bytes, arguments.inspect
      end
    end
  end

  test "the command joins several images" do
    in_folder do |dir|
      inputs = [[6, 4], [3, 5], [6, 4]].each_with_index.map { |size, index| picture(dir, "#{index}.png", noise(*size, index)) }
      images = inputs.map { |path| Tessel.read(path) }
      output = File.join(dir, "new", "out.png")
      bytes = -> { Tessel.read(output).bytes }
      assert_equal [0, "#{output}\n", ""], command(*inputs, "montage", "--cols", "2", "--label", "-o", output)
      assert_equal Retouch::Operations.montage(images, cols: 2, labels: %w[0.png 1.png 2.png]).bytes, bytes.call
      assert_equal [1, "", "retouch: refusing to overwrite #{output}; use --force\n"], command(*inputs, "append", "-o", output)
      assert_equal bytes.call, Retouch.montage(inputs, cols: 2, labels: true).to_image.bytes
      assert_equal Retouch::Operations.montage(images, labels: ["0.png", 1, 2]).bytes, Retouch.montage([inputs[0], *images.drop(1)], labels: true).to_image.bytes
      assert_equal [0, "retouch #{inputs.join(" ")} append -o #{output}\n", ""], command(*inputs, "append", "-o", output, "--dry-run")
      assert_equal 0, command(*inputs, "append", "--gap", "2", "-o", output, "--force").first
      assert_equal Retouch::Operations.append(images, gap: 2).bytes, bytes.call

      different = Retouch::Operations.diff(images[0], images[2], threshold: 90, color: "#00ff00")
      assert_equal [0, format("%<rate>.2f%% pixels differ\n%<output>s\n", rate: different[:rate] * 100, output:), ""], command(inputs[0], inputs[2], "diff", "--threshold", "90", "--color", "#00ff00", "-o", output, "--force")
      assert_equal different[:image].bytes, bytes.call

      atlas = File.join(dir, "v1.2", "atlas.png")
      assert_equal 0, command(*inputs, "spritesheet", "--gap", "1", "-o", atlas).first
      sheet, places = Retouch::Operations.spritesheet(images, gap: 1)
      assert_equal [sheet.bytes, JSON.pretty_generate(places)], [Tessel.read(atlas).bytes, File.read(File.join(dir, "v1.2", "atlas.json"))]

      { "loop.gif" => [[], true], "once.gif" => [%w[--no-loop], false], "again.gif" => [%w[--no-loop --loop], true] }.each do |name, (options, repeats)|
        path = File.join(dir, name)
        assert_equal 0, command(inputs[0], inputs[2], "animate", "--delay", "0.2", *options, "-o", path).first
        assert_equal [repeats, 2], [File.binread(path).include?("NETSCAPE2.0"), Retouch::Operations.read_animation(path).frames.length], name
      end
    end
  end

  test "the command changes every frame of an animation" do
    in_folder do |dir|
      frames = Array.new(3) { |index| noise(8, 6, index) }
      input = File.join(dir, "in.apng")
      Flipbook.write(input, frames, delay: [0.1, 0.2, 0.3], loop: false)
      { %w[resize 4x flip] => ->(frame) { Retouch.from_image(frame).resize("4x").flip }, %w[flip resize 4x] => ->(frame) { Retouch.from_image(frame).flip.resize("4x") }, %w[invert] => ->(frame) { Retouch.from_image(frame).invert } }.each do |arguments, edit|
        output = File.join(dir, "out.apng")
        assert_equal 0, command(input, *arguments, "-o", output, "--force").first
        animation = Retouch::Operations.read_animation(output)
        assert_equal frames.map { |frame| edit.call(frame).to_image.bytes }, animation.frames.map(&:bytes), arguments.inspect
        assert_equal [[0.1, 0.2, 0.3], false], [animation.delays.map { |delay| delay.to_f.round(3) }, animation.loop]
      end
      still = File.join(dir, "out.png")
      assert_equal 0, command(input, "invert", "-o", still).first
      assert_equal Retouch.from_image(frames[0]).invert.to_image.bytes, Tessel.read(still).bytes
    end
  end

  test "the command stands between pipes" do
    in_folder do |dir|
      image = noise(6, 4)
      input = picture(dir, "in.png", image)
      status, out, err = command("-", "flip", "-o", "-", input: File.binread(input))
      assert_equal [0, "", image.flip_vertical.bytes], [status, err, Tessel::PNG.decode(out.b).bytes]
      output = File.join(dir, "out.png")
      assert_equal [0, "#{output}\n", ""], command("-", "flip", "-o", output, input: File.binread(input))
      assert_equal image.flip_vertical.bytes, Tessel.read(output).bytes
      status, out, = command("-", input, "append", "-o", "-", input: File.binread(input))
      assert_equal [0, 8], [status, Tessel::PNG.decode(out.b).height]
      status, out, err = command("-", "flip", "-o", "-", input: "no image")
      assert_equal [1, "", true, false], [status, out, err.include?("the standard input"), err.include?("stdin")]
      status, out, = command("info", "-", "--palette", "3", input: File.binread(input))
      assert_equal [0, "-", 3], [status, *JSON.parse(out).then { |info| [info["path"], info["palette"].length] }]
    end
  end

  test "the command explains itself" do
    help = command("--help")
    assert_equal [0, ""], help.values_at(0, 2)
    assert_equal [help] * 3, [command, command("-h"), command("help")]
    Retouch::CLI::OPERATIONS.each do |name|
      status, out, err = command("help", name)
      assert_equal [0, ""], [status, err]
      assert_match(/\Aretouch INPUTS #{name} .*-o OUTPUT\n\z/, out)
      assert_equal out, command(name, "--help")[1]
      assert_include help[1], name
    end
    assert_equal [2, "", "retouch: unknown operation: blurr (did you mean blur?)\nRun 'retouch --help' for usage.\n"], command("help", "blurr")
    assert_equal [2, "", "retouch: missing operation\nRun 'retouch --help' for usage.\n"], command("in.png")
    assert_equal([2, "", "retouch: use either --fps or --delay\n"], command("a.png", "b.png", "animate", "--fps", "3", "--delay", "1", "-o", "x.gif").then { |status, out, err| [status, out, err.sub("invalid argument: ", "")] })
  end
end
