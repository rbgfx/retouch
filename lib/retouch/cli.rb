# frozen_string_literal: true

require "etc"
require "json"
require "optparse"
require "tmpdir"

module Retouch
  class CLI
    OPERATIONS = %w[
      resize thumbnail crop flip flop rotate perspective pad extend border trim
      grayscale invert brightness contrast gamma levels normalize threshold saturate hue colorblind sepia tint opacity transparent quantize
      blur sharpen pixelate normalmap spotlight overlay watermark text rect ellipse arrow badge round shadow background
      montage append spritesheet animate diff
    ].freeze
    MULTI_IMAGE_OPERATIONS = %w[montage append spritesheet animate diff].freeze
    OPERATION_USAGE = {
      "resize" => "GEOMETRY [--filter nearest|bilinear|bicubic|lanczos3] [--gravity POSITION]",
      "thumbnail" => "GEOMETRY [--filter FILTER]",
      "crop" => "GEOMETRY [--gravity POSITION]",
      "rotate" => "DEGREES [--background COLOR]",
      "perspective" => "X1 Y1 X2 Y2 X3 Y3 X4 Y4 [--size WIDTHxHEIGHT]",
      "pad" => "PIXELS [--color COLOR]",
      "extend" => "WIDTH HEIGHT [--color COLOR] [--gravity POSITION]",
      "border" => "PIXELS [COLOR]",
      "trim" => "[--color COLOR] [--fuzz 0..255]",
      "brightness" => "-255..255",
      "contrast" => "FACTOR",
      "gamma" => "GAMMA",
      "levels" => "BLACK WHITE [--gamma GAMMA]",
      "normalize" => "[--clip SHARE]",
      "threshold" => "[0..255]",
      "saturate" => "FACTOR",
      "hue" => "DEGREES",
      "colorblind" => "[protanopia|deuteranopia|tritanopia]",
      "sepia" => "[--amount 0..1]",
      "tint" => "COLOR [--amount 0..1]",
      "opacity" => "0..1",
      "transparent" => "COLOR [--fuzz 0..255]",
      "quantize" => "[--colors 2..256] [--dither none|ordered|floyd-steinberg]",
      "blur" => "SIGMA [--region WIDTHxHEIGHT+X+Y]",
      "sharpen" => "SIGMA [--amount FACTOR]",
      "pixelate" => "BLOCK_SIZE [--region WIDTHxHEIGHT+X+Y]",
      "normalmap" => "[--height PIXELS] [--tile]",
      "spotlight" => "WIDTHxHEIGHT+X+Y... [--amount 0..1] [--color COLOR]",
      "overlay" => "IMAGE [--x X] [--y Y] [--gravity POSITION] [--margin PIXELS] [--opacity 0..1] [--mode MODE]",
      "watermark" => "IMAGE [composite options]",
      "text" => "TEXT [--at POSITION | --x X --y Y] [--size PIXELS] [--font FILE|NAME]... [--color COLOR] [--background COLOR] [--padding PIXELS] [--width PIXELS] [--align left|center|right|justify] [--vertical [--height PIXELS]] [--outline COLOR] [--outline-width PIXELS] [--no-antialias]",
      "rect" => "X Y WIDTH HEIGHT [COLOR] [--fill | --line-width PIXELS]",
      "ellipse" => "X Y WIDTH HEIGHT [COLOR] [--fill | --line-width PIXELS]",
      "arrow" => "X1 Y1 X2 Y2 [COLOR] [--width PIXELS] [--head PIXELS]",
      "badge" => "LABEL X Y [COLOR] [--size PIXELS] [--text-color COLOR] [--font FILE|NAME]...",
      "round" => "RADIUS",
      "shadow" => "SIGMA [--color COLOR] [--x PIXELS] [--y PIXELS]",
      "background" => "COLOR [COLOR] [--angle DEGREES]",
      "montage" => "[--cols N] [--tile GEOMETRY] [--gap PIXELS] [--background COLOR] [--label]",
      "append" => "[--direction vertical|horizontal] [--gap PIXELS] [--background COLOR]",
      "spritesheet" => "[--max-width PIXELS] [--gap PIXELS] [--background COLOR]",
      "animate" => "(--fps RATE | --delay SECONDS) [--no-loop] [--colors 2..256] [--dither none|ordered|floyd-steinberg]",
      "diff" => "[--threshold 0..255] [--color COLOR]"
    }.freeze

    def self.run(argv, out: $stdout, err: $stderr, input: $stdin)
      new(argv, out:, err:, input:).run
    rescue ArgumentError, OptionParser::ParseError => e
      err.puts("retouch: #{explain(e)}")
      2
    end

    # Integer() and Float() explain wrong values to programmers.
    def self.explain(error)
      error.message.sub(/\Ainvalid value for (Integer|Float)\(\): /) { Regexp.last_match(1) == "Integer" ? "not a whole number: " : "not a number: " }
    end

    def initialize(argv, out:, err:, input: $stdin)
      @args = argv.dup
      @out = out
      @err = err
      @in = input
      @options = { level: 6, jobs: Etc.nprocessors.clamp(1, 8), loop: true }
      read_global_options
      raise ArgumentError, "PNG level must be between 0 and 9" unless @options[:level].between?(0, 9)
      raise ArgumentError, "JPEG quality must be between 1 and 100" unless @options.fetch(:quality, 90).between?(1, 100)
      raise ArgumentError, "jobs must be positive" unless @options[:jobs].positive?
    end

    def run
      return announce(VERSION) if @options[:version]
      return help(@args.find { |token| OPERATIONS.include?(token) }) if @options[:help] || @args.empty?
      return info_command if @args.first == "info"
      return help(@args[1]) if @args.first == "help"

      operation_at = @args.index { |token| OPERATIONS.include?(token) }
      option = @args[0...operation_at].find { |token| token.match?(/\A--?[a-z]/i) && !File.exist?(token) }
      return fail_usage(unknown_option(option)) if option

      misspelled = @args[1...operation_at]&.find { |token| token.match?(/\A[a-z][a-z-]*\z/i) && !File.exist?(token) }
      return fail_usage(Pipeline.unknown_operation(misspelled, OPERATIONS)) if misspelled
      return fail_usage("missing operation") unless operation_at || @options[:output]

      # Without an operation, the command only changes the format.
      inputs = @args.shift(operation_at || @args.length)
      return fail_usage("at least one input file is required") if inputs.empty?
      return fail_usage("an output path with -o is required") unless @options[:output]
      return with_pipes(inputs) { |files| edit(files) } if [*inputs, @options[:output]].include?("-")

      edit(inputs)
    rescue StandardError => e
      @err.puts("retouch: #{e.message.sub(/ @ \w+(?= - )/, "")}")
      @err.puts(e.backtrace.first) if @options[:verbose]
      1
    end

    private

    # Lets - stand for the standard input among the inputs, and for a PNG on the standard output after -o.
    def with_pipes(inputs)
      Dir.mktmpdir do |directory|
        source, result = %w[stdin stdout.png].map { |name| File.join(directory, name) }
        File.binwrite(source, @in.binmode.read) if inputs.include?("-")
        to_pipe = @options[:output] == "-"
        @options.update(output: result, quiet: true) if to_pipe
        status = yield(inputs.map { |input| input == "-" ? source : input })
        @out.binmode.write(File.binread(result)) if to_pipe && File.file?(result)
        status
      rescue Error => e
        raise Error, e.message.gsub(source, "the standard input")
      end
    end

    # ImageMagick writes operations with a dash.
    def unknown_option(option)
      name = option.sub(/\A-+/, "")
      "unknown option: #{option}#{" (write the operation without dashes: #{name})" if OPERATIONS.include?(name)}"
    end

    def edit(inputs)
      operation = @args.first
      @options[:output] = Batch.template(@options[:output]) unless MULTI_IMAGE_OPERATIONS.include?(operation)
      ImageIO.check_output(@options[:output], animations: !MULTI_IMAGE_OPERATIONS.include?(operation)) unless operation == "animate" || File.extname(@options[:output]).include?("{")
      parsed = parse_cli_operations(@args)
      return 2 unless parsed

      if MULTI_IMAGE_OPERATIONS.include?(operation)
        return fail_usage("#{operation} must be the only operation in its command") unless parsed.one?

        multi_image_command(inputs, operation, parsed.fetch(0))
      else
        image_command(inputs, parsed)
      end
    end

    def read_global_options
      remaining = []
      until @args.empty?
        token = @args.shift
        case token
        when "-h", "--help" then @options[:help] = true
        when "--version", "-v" then @options[:version] = true
        when "-o", "--output" then @options[:output] = require_value(token)
        when "--dry-run" then @options[:dry_run] = true
        when "--verbose" then @options[:verbose] = true
        when "--quiet" then @options[:quiet] = true
        when "--force" then @options[:force] = true
        when "--strip" then @options[:strip] = true
        when "--optimize" then @options[:optimize] = true
        when "--loop" then @options[:loop] = true
        when "--no-loop" then @options[:loop] = false
        when "--quality" then @options[:quality] = Integer(require_value(token))
        when "--level" then @options[:level] = Integer(require_value(token))
        when "--jobs" then @options[:jobs] = Integer(require_value(token))
        else remaining << token
        end
      end
      @args = remaining
    end

    def require_value(option)
      value = @args.shift
      raise OptionParser::MissingArgument, option unless value

      value
    end

    def parse_operations(tokens)
      operations = []
      until tokens.empty?
        name = tokens.shift
        raise ArgumentError, Pipeline.unknown_operation(name, OPERATIONS) unless OPERATIONS.include?(name)

        args, options = case name
                        when "resize", "thumbnail", "crop"
                          [[required(tokens, "geometry")], read_options(tokens, filter: :symbol, gravity: :symbol)]
                        when "rotate" then [[Float(required(tokens, name))], read_options(tokens, background: :color)]
                        when "perspective" then [Array.new(8) { |index| Float(required(tokens, "#{index.even? ? "x" : "y"}#{(index / 2) + 1}")) }, read_options(tokens, size: :string)]
                        when "pad" then [[Integer(required(tokens, name))], read_options(tokens, color: :color)]
                        when "extend" then [[Integer(required(tokens, name)), Integer(required(tokens, name))], read_options(tokens, color: :color, gravity: :symbol)]
                        when "border" then [[Integer(required(tokens, name)), optional_color(tokens) || "#000000"], {}]
                        when "trim" then [[], read_options(tokens, fuzz: :integer, color: :color)]
                        when "brightness", "contrast", "gamma", "saturate", "hue", "opacity" then [[Float(required(tokens, name))], {}]
                        when "levels" then [[Float(required(tokens, "black")), Float(required(tokens, "white"))], read_options(tokens, gamma: :float)]
                        when "normalize" then [[], read_options(tokens, clip: :float)]
                        when "threshold" then [tokens.first&.match?(/\A\d/) ? [Float(tokens.shift)] : [], {}]
                        when "colorblind" then [tokens.first&.end_with?("opia") ? [tokens.shift] : [], {}]
                        when "sepia" then [[], read_options(tokens, amount: :float)]
                        when "tint" then [[required(tokens, "color")], read_options(tokens, amount: :float)]
                        when "transparent" then [[required(tokens, "color")], read_options(tokens, fuzz: :integer)]
                        when "quantize" then [[], read_options(tokens, colors: :integer, dither: :symbol)]
                        when "blur" then [[Float(required(tokens, name))], read_options(tokens, region: :string)]
                        when "sharpen" then [[Float(required(tokens, name))], read_options(tokens, amount: :float)]
                        when "pixelate" then [[Integer(required(tokens, name))], read_options(tokens, region: :string)]
                        when "normalmap" then [[], read_options(tokens, height: :float, tile: :flag)]
                        when "spotlight"
                          regions = [required(tokens, "region")]
                          regions << tokens.shift while tokens.first&.match?(/\A\d/)
                          [regions, read_options(tokens, amount: :float, color: :color)]
                        when "overlay", "watermark"
                          [[ImageIO.read(required(tokens, "overlay image"))], read_options(tokens, x: :integer, y: :integer, gravity: :symbol, margin: :integer, opacity: :float, mode: :symbol)]
                        when "text"
                          string = required(tokens, "text")
                          options = read_options(tokens, x: :integer, y: :integer, at: :symbol, size: :integer, font: :list, color: :color, background: :color, padding: :integer, width: :integer, align: :symbol, vertical: :flag, height: :integer, outline: :color, outline_width: :integer,
                                                         no_antialias: :flag)
                          options[:antialias] = false if options.delete(:no_antialias)
                          [[string], options]
                        when "rect", "ellipse"
                          [[Integer(required(tokens, "x")), Integer(required(tokens, "y")), Integer(required(tokens, "width")), Integer(required(tokens, "height")), optional_color(tokens) || "#ffffff"], read_options(tokens, fill: :flag, line_width: :integer)]
                        when "arrow"
                          [[Integer(required(tokens, "x1")), Integer(required(tokens, "y1")), Integer(required(tokens, "x2")), Integer(required(tokens, "y2")), optional_color(tokens) || "#ffffff"], read_options(tokens, width: :integer, head: :float)]
                        when "badge"
                          [[required(tokens, "label"), Integer(required(tokens, "x")), Integer(required(tokens, "y")), optional_color(tokens) || "#e11d48"], read_options(tokens, size: :integer, text_color: :color, font: :list)]
                        when "round" then [[Integer(required(tokens, name))], {}]
                        when "shadow" then [[Float(required(tokens, name))], read_options(tokens, color: :color, x: :integer, y: :integer)]
                        when "background" then [[required(tokens, "color"), optional_color(tokens)], read_options(tokens, angle: :float)]
                        when "montage" then [[], read_options(tokens, cols: :integer, tile: :string, gap: :integer, background: :color, label: :flag)]
                        when "append" then [[], read_options(tokens, direction: :symbol, gap: :integer, background: :color)]
                        when "spritesheet" then [[], read_options(tokens, max_width: :integer, gap: :integer, background: :color)]
                        when "animate"
                          options = read_options(tokens, fps: :float, delay: :float, colors: :integer, dither: :symbol)
                          raise OptionParser::InvalidArgument, "use either --fps or --delay" if options.key?(:fps) && options.key?(:delay)
                          raise OptionParser::MissingArgument, "--fps or --delay" unless options.key?(:fps) || options.key?(:delay)

                          [[], options]
                        when "diff" then [[], read_options(tokens, threshold: :float, color: :color)]
                        when "grayscale", "invert", "flip", "flop" then [[], {}]
                        end
        operations << [name, args, options]
      end
      operations
    rescue ArgumentError => e
      explained = self.class.explain(e)
      raise if explained == e.message

      # A command can have many operations with numbers.
      raise ArgumentError, "#{name}: #{explained}"
    end

    def parse_cli_operations(tokens)
      parse_operations(tokens)
    rescue ArgumentError, OptionParser::ParseError => e
      @err.puts("retouch: #{self.class.explain(e)}")
      nil
    end

    def read_options(tokens, specification)
      options = {}
      while tokens.first&.start_with?("--")
        option = tokens.shift.delete_prefix("--").tr("-", "_").to_sym
        type = specification[option]
        raise ArgumentError, unknown_option("--#{option.to_s.tr("_", "-")}") unless type

        options[option] = if type == :flag
                            true
                          else
                            value = required(tokens, option)
                            case type
                            when :integer then Integer(value)
                            when :float then Float(value)
                            when :symbol then value.tr("-", "_").to_sym
                            when :list then options[option] ? [*options[option], value] : value
                            else value
                            end
                          end
      end
      options
    end

    def optional_color(tokens)
      tokens.shift unless tokens.empty? || tokens.first.start_with?("--") || OPERATIONS.include?(tokens.first)
    end

    def required(tokens, name)
      value = tokens.shift
      raise OptionParser::MissingArgument, name unless value

      value
    end

    def image_command(inputs, operations)
      expanded = expand_inputs(inputs)
      return fail_usage("no input files matched") if expanded.empty?

      batch = several?(inputs, expanded) || @options[:output].include?("{")
      if batch
        return fail_usage("batch output must be a folder such as out/ or a template such as {name}.png") if expanded.length > 1 && !@options[:output].include?("{")

        outputs = Batch.run(expanded, to: @options[:output], jobs: @options[:jobs], force: @options[:force], dry_run: @options[:dry_run], animations: true) do |input, output|
          convert(input, operations, output)
        end
        outputs.each { |path| announce(path) } if @options[:dry_run] || !@options[:quiet]
        return 0
      end

      output = @options[:output]
      return announce(["retouch", expanded.first, *operations.map(&:first), "-o", output].join(" ")) if @options[:dry_run]
      raise Error, "input file does not exist: #{expanded.first}" unless File.file?(expanded.first)
      raise Error, "refusing to overwrite #{output}; use --force" if File.exist?(output) && !@options[:force]

      FileUtils.mkdir_p(File.dirname(output)) unless File.dirname(output) == "."
      convert(expanded.first, operations, output, jobs: @options[:jobs])
      announce(output)
    end

    def multi_image_command(inputs, name, (_operation, _arguments, options))
      paths = expand_inputs(inputs)
      return fail_usage("no input files matched") if paths.empty?
      return fail_usage("#{name} expects at least two images") if paths.length < 2
      return fail_usage("diff expects exactly two images") if name == "diff" && paths.length != 2

      output = @options[:output]
      manifest = spritesheet_manifest_path(output) if name == "spritesheet"
      outputs = name == "spritesheet" ? [output, manifest] : [output]
      return announce("retouch #{paths.join(" ")} #{name} -o #{output}") if @options[:dry_run]
      if !@options[:force] && (existing = outputs.find { |path| File.exist?(path) })
        raise Error, "refusing to overwrite #{existing}; use --force"
      end

      FileUtils.mkdir_p(File.dirname(output)) unless File.dirname(output) == "."
      images = Batch.load_images(paths, tile: options.delete(:tile), jobs: @options[:jobs])
      case name
      when "montage"
        options[:labels] = paths.map { |path| File.basename(path) } if options.delete(:label)
        Operations.montage(images, **options).then { |image| ImageIO.write(image, output, **save_options) }
      when "append"
        Operations.append(images, **options).then { |image| ImageIO.write(image, output, **save_options) }
      when "spritesheet"
        image, placements = Operations.spritesheet(images, **options)
        ImageIO.write(image, output, **save_options)
        File.write(manifest, JSON.pretty_generate(placements))
      when "animate"
        Operations.animate(images, output, **options, loop: @options[:loop])
      when "diff"
        result = Operations.diff(images[0], images[1], **options)
        ImageIO.write(result[:image], output, **save_options)
        announce(format("%.2f%% pixels differ", result[:rate] * 100))
      end
      announce(output)
    end

    def save_options
      @options.slice(:level, :strip, :optimize, :quality)
    end

    # A GIF or APNG output gets every frame of the input, and other formats the first one.
    def convert(input, operations, output, jobs: 1)
      return process(input, operations).save(output, **save_options) unless ImageIO.animation?(output)

      animation = Operations.read_animation(input)
      name, args, options = operations.first
      resizer = Operations::FrameResizer.new(*args, **options) if %w[resize thumbnail].include?(name)
      frames = Batch.load_images(animation.frames, jobs:) do |frame|
        next apply_operations(Retouch.from_image(frame), operations).to_image unless resizer

        apply_operations(Retouch.from_image(measure(name) { resizer.call(frame) }), operations.drop(1)).to_image
      end
      Flipbook.write(output, frames, delay: animation.delays, loop: animation.loop, jobs:)
    end

    def process(path, operations)
      name, (geometry,), options = operations.first
      return apply_operations(Retouch.open(path), operations) unless %w[resize thumbnail].include?(name)

      image = measure(name) { ImageIO.thumbnail(path, geometry, operation: name, **options) }
      apply_operations(Retouch.from_image(image), operations.drop(1))
    end

    def measure(name)
      return yield unless @options[:verbose]

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      yield.tap { announce(format("%<name>s %<elapsed>.3fs", name:, elapsed: Process.clock_gettime(Process::CLOCK_MONOTONIC) - started)) }
    end

    def apply_operations(pipeline, operations)
      operations.reduce(pipeline) do |current, (name, args, options)|
        result = current.public_send(name, *args, **options)
        # A pipeline does its work only when somebody asks for the image.
        @options[:verbose] ? Retouch.from_image(measure(name) { result.to_image }) : result
      end
    end

    def expand_inputs(inputs)
      inputs.flat_map { |input| Batch.files(input) }
    end

    def several?(inputs, expanded)
      expanded.length > 1 || inputs.any? { |input| Batch.glob?(input) || File.directory?(input) }
    end

    def spritesheet_manifest_path(output)
      File.extname(output).empty? ? "#{output}.json" : output.sub(%r{\.[^./]+\z}, ".json")
    end

    def info_command
      @args.shift
      colors = nil
      OptionParser.new { |parser| parser.on("--palette N", Integer) { |value| colors = value } }.parse!(@args)
      return fail_usage("info expects an input file") if @args.empty?

      with_pipes(@args) do |files|
        expanded = expand_inputs(files)
        next fail_usage("no input files matched") if expanded.empty?

        piped = files[@args.index("-") || files.length]
        images = expanded.map do |path|
          image = ImageIO.read(path)
          { path: path == piped ? "-" : path, **Operations.info(image), **(colors ? { palette: Operations.palette(image, colors:) } : {}) }
        end
        # One named file gives an object, and everything that can stand for several files gives an array.
        announce(JSON.pretty_generate(several?(files, expanded) ? images : images.first))
      end
    end

    def fail_usage(message)
      @err.puts("retouch: #{message}")
      @err.puts("Run 'retouch --help' for usage.")
      2
    end

    def announce(message)
      @out.puts(message) unless @options[:quiet]
      0
    end

    def help(operation = nil)
      if operation
        raise ArgumentError, Pipeline.unknown_operation(operation, OPERATIONS) unless OPERATIONS.include?(operation)

        @out.puts("retouch INPUTS #{operation} #{OPERATION_USAGE.fetch(operation, "")} -o OUTPUT")
        return 0
      end
      @out.puts <<~HELP
        Retouch edits PNG, JPEG, PPM, and BMP images with a Ruby API and CLI.

        Usage: retouch INPUT [INPUT ...] OPERATION [ARGUMENTS] -o OUTPUT
               retouch 'INPUTS/*.png' OPERATION [ARGUMENTS] [OPERATION ...] -o FOLDER/
               retouch INPUT -o OUTPUT                           # writes another format, such as JPEG or ICO
               retouch INPUT OPERATION [ARGUMENTS] -o - | ...    # - is the standard input or output
               retouch info INPUT [INPUT ...] [--palette N]      # prints sizes, formats, and numbers of colors as JSON
               retouch help OPERATION
               retouch --version

        Operations: #{OPERATIONS.join(" ")}
        Global: -o PATH --force --dry-run --verbose --quiet --strip --optimize --level 0..9 --quality 1..100 --jobs N --loop --no-loop
      HELP
      0
    end
  end
end
