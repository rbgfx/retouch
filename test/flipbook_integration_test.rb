# frozen_string_literal: true

require_relative "test_helper"

class FlipbookIntegrationTest < Test::Unit::TestCase
  test "Flipbook 0.4 reads GIF frames and writes GIF and APNG animations" do
    begin
      require "flipbook"
    rescue LoadError
      omit "optional flipbook >= 0.4.0 is not installed"
    end
    omit "flipbook >= 0.4.0 is required" if Gem::Version.new(Flipbook::VERSION) < Gem::Version.new("0.4.0")

    Dir.mktmpdir do |dir|
      red = Tessel::Image.new(2, 2, fill: "#ff0000")
      green = Tessel::Image.new(2, 2, fill: "#00ff00")
      gif = File.join(dir, "animation.gif")
      apng = File.join(dir, "animation.apng")

      Retouch::Operations.animate([red, green], gif, fps: 2)
      all_frames = Retouch.open_gif(gif)
      assert_equal 2, all_frames.length
      assert_equal [255, 0, 0, 255], all_frames[0][0, 0]
      assert_equal [0, 255, 0, 255], all_frames[1][0, 0]
      assert_equal [255, 0, 0, 255], Retouch.open_gif(gif, frame: :first).to_image[0, 0]
      assert_equal [0, 255, 0, 255], Retouch.open_gif(gif, frame: 1).to_image[0, 0]
      assert_equal [0, 255, 0, 255], Retouch.open_gif(gif, frame: -1).to_image[0, 0]
      assert_raise(IndexError) { Retouch.open_gif(gif, frame: 2) }
      if Flipbook.respond_to?(:each_frame)
        pixels = red.width * red.height
        assert_equal [255, 0, 0, 255], Retouch.open_gif(gif, frame: :first, max_total_pixels: pixels).to_image[0, 0]
        assert_raise(Flipbook::Error) { Retouch.open_gif(gif, frame: 1, max_total_pixels: pixels) }
      end
      assert_equal "GIF", Retouch.open(gif).info[:format]

      Retouch::Operations.animate([red, green], apng, fps: 2)
      bytes = File.binread(apng)
      assert_equal Tessel::SIGNATURE, bytes.byteslice(0, 8)
      assert_include bytes, "acTL"
      assert_include bytes, "fdAT"

      first = File.join(dir, "first.png")
      second = File.join(dir, "second.png")
      cli_gif = File.join(dir, "cli.gif")
      red.write(first)
      green.write(second)
      assert_equal 0, Retouch::CLI.run([first, second, "animate", "--delay", "0.08", "--no-loop", "-o", cli_gif], out: StringIO.new, err: StringIO.new)
      assert_equal 2, Retouch.open_gif(cli_gif).length

      cli_apng = File.join(dir, "cli.apng")
      assert_equal 0, Retouch::CLI.run([first, second, "animate", "--fps", "12", "-o", cli_apng], out: StringIO.new, err: StringIO.new)
      assert_include File.binread(cli_apng), "acTL"

      invalid_err = StringIO.new
      assert_equal 2, Retouch::CLI.run([first, second, "animate", "--fps", "12", "--delay", "0.08", "-o", File.join(dir, "invalid.gif")], out: StringIO.new, err: invalid_err)
      assert_include invalid_err.string, "use either --fps or --delay"
    end
  end

  test "the command edits every frame of an animation" do
    begin
      require "flipbook"
    rescue LoadError
      omit "optional flipbook is not installed"
    end
    omit "flipbook >= 0.6.0 is required" if Gem::Version.new(Flipbook::VERSION) < Gem::Version.new("0.6.0")

    Dir.mktmpdir do |dir|
      paths = %w[one.gif two.gif].map { |name| File.join(dir, name) }
      frames = ["#ff0000", "#00ff00", "#0000ff"].map { |color| Tessel::Image.new(4, 2, fill: color) }
      paths.each { |path| Flipbook.write(path, frames, delay: [0.1, 0.2, 0.3], loop: 2) }
      run = lambda do |*arguments|
        err = StringIO.new
        [Retouch::CLI.run([*arguments, "--quiet"], out: StringIO.new, err:), err.string]
      end

      output = File.join(dir, "out.gif")
      assert_equal [0, ""], run.call(paths.first, "invert", "extend", "4", "4", "-o", output)
      animation = Flipbook.read_animation(output)
      assert_equal([[0, 255, 255, 255], [255, 0, 255, 255], [255, 255, 0, 255]], animation.frames.map { |frame| frame[1, 1] })
      assert_equal [[4, 4], [1r / 10, 1r / 5, 3r / 10], 2], [[animation.frames.first.width, animation.frames.first.height], animation.delays, animation.loop]

      assert_equal [0, ""], run.call(*paths, "flip", "-o", File.join(dir, "all/"))
      assert_equal([3, 3], Dir[File.join(dir, "all/*.gif")].map { |path| Flipbook.read(path).length })
      assert_equal [0, ""], run.call(paths.first, "flip", "-o", File.join(dir, "first.png"))
      assert_equal [255, 0, 0, 255], Tessel.read(File.join(dir, "first.png"))[0, 0]

      status, message = run.call(File.join(dir, "first.png"), "flip", "-o", File.join(dir, "still.gif"))
      assert_equal 1, status
      assert_match(/first\.png: PNG contains no animation/, message)
    end
  end
end
