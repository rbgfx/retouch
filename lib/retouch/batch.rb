# frozen_string_literal: true

module Retouch
  class Batch
    def self.expand(inputs)
      in_order(Array(inputs).flat_map { |input| files(input) })
    end

    # A folder stands for its images.
    def self.files(input)
      input = String(input)
      return in_order(Dir.glob(input)) if glob?(input)
      return [input] unless File.directory?(input)

      # Dir.glob does not ignore the case on Linux, so a pattern would miss names such as IMG_1.JPG.
      in_order(Dir.children(input).grep(/\A[^.].*\.(?:png|jpe?g|ppm|bmp)\z/i).map { |name| File.join(input, name) })
    end

    # Numbers in the names count as numbers, so that frame10.png follows frame9.png.
    def self.in_order(paths)
      paths.sort_by { |path| path.b.scan(/\d+|\D+/).map { |part| part.match?(/\A\d/) ? [0, part.to_i, part] : [1, 0, part] } }
    end
    private_class_method :in_order

    def self.glob?(input)
      String(input).match?(/[?*{\[]/) && !File.exist?(input)
    end

    # A folder keeps the name of each input.
    def self.template(output)
      output = String(output)
      output.end_with?("/") || File.directory?(output) ? File.join(output, "{name}.{ext}") : output
    end

    def self.output_path(template, input, index)
      String(template).gsub(/\{([^}]+)\}/) do
        token = Regexp.last_match(1)
        case token
        when "name" then File.basename(input, File.extname(input))
        when "ext" then File.extname(input).delete_prefix(".")
        when "dir" then File.dirname(input)
        when /\Aindex(?::(\d+))?\z/ then format("%0*d", Regexp.last_match(1).to_i, index)
        else raise ArgumentError, "unknown output template token in #{template}"
        end
      end
    end

    def self.run(inputs, to:, jobs: 1, force: false, dry_run: false, animations: false, &block)
      paths = expand(inputs)
      raise Error, "no input files matched" if paths.empty?
      raise Error, "input file does not exist: #{paths.find { |path| !File.file?(path) }}" unless paths.all? { |path| File.file?(path) }

      template = template(to)
      outputs = paths.each_with_index.map { |path, index| output_path(template, path, index) }
      outputs.each { |path| ImageIO.check_output(path, animations:) }
      resolved_outputs = outputs.map { |path| destination_key(path) }
      raise Error, "output template produces duplicate paths" unless resolved_outputs.uniq.length == outputs.length

      jobs = Integer(jobs)
      raise ArgumentError, "jobs must be positive" unless jobs.positive?
      if !force && (existing = outputs.find { |path| File.exist?(path) })
        raise Error, "refusing to overwrite #{existing}; use --force, or force: true in Ruby"
      end
      return outputs if dry_run

      outputs.map { |path| File.dirname(path) }.uniq.each { |folder| FileUtils.mkdir_p(folder) unless folder == "." }
      jobs = [jobs, paths.length].min
      pairs = paths.zip(outputs)
      if jobs > 1 && Process.respond_to?(:fork)
        run_in_processes(pairs, jobs, &block)
      else
        pairs.each(&block)
      end
      outputs
    end

    # Each process takes the next file when it is done with one, because Ruby compiles the code of a new process again.
    def self.run_in_processes(pairs, jobs)
      queue, numbers = IO.pipe(binmode: true)
      children = Array.new(jobs) do
        Process.fork do
          trap("INT") { exit! 130 }
          numbers.close
          failed = false
          while (number = queue.read_nonblock(4, exception: false))
            next queue.wait_readable if number == :wait_readable

            begin
              yield pairs[number.unpack1("N")]
            rescue StandardError => e
              $stderr.write("retouch: #{e.message}\n")
              failed = true
            end
          end
          exit!(failed ? 1 : 0)
        ensure
          exit!(1)
        end
      end
      queue.close
      begin
        pairs.each_index { |index| numbers.write([index].pack("N")) }
      rescue Errno::EPIPE
        nil # All processes have ended early.
      end
      numbers.close
      raise Error, "one or more batch jobs failed" unless children.map { |pid| Process.wait2(pid).last.success? }.all?
    end
    private_class_method :run_in_processes

    # Reads up to jobs images at a time and keeps their order. Each process takes its turn for the next
    # image, because starting one for every image copies the memory table of this process each time.
    # With a tile, a large image is forgotten once it is resized. A block turns a source into its image instead.
    def self.load_images(sources, tile: nil, jobs: 1, &block)
      raise Error, "no input files matched" if sources.empty?

      jobs = Integer(jobs)
      raise ArgumentError, "jobs must be positive" unless jobs.positive?

      load = block || lambda do |source|
        image = case source
                when String then next tile ? ImageIO.thumbnail(source, tile) : ImageIO.read(source)
                else ImageIO.read(source)
                end
        tile ? Operations.resize(image, tile) : image
      end
      return sources.map(&load) if jobs == 1 || !Process.respond_to?(:fork)

      readers = []
      jobs = [jobs, sources.length].min
      jobs.times do |worker|
        reader, writer = IO.pipe(binmode: true)
        Process.detach(Process.fork do
          [*readers, reader].each(&:close)
          worker.step(sources.length - 1, jobs) do |index|
            image = load.call(sources[index])
            writer << [image.width, image.height].pack("N2") << image.bytes
          end
          writer.close
          exit!(0)
        ensure
          exit!(1)
        end)
        writer.close
        readers << reader
      end
      sources.each_with_index.map do |source, index|
        reader = readers[index % jobs]
        width, height = reader.read(8).to_s.unpack("N2")
        pixels = reader.read(width * height * 4) if height
        # An image whose process failed is loaded here, which also raises its error.
        height && pixels&.bytesize == width * height * 4 ? Tessel::Image.from_rgba(width, height, pixels) : load.call(source)
      end
    ensure
      # A process that still writes stops when nobody reads its images.
      readers&.each(&:close)
    end

    def self.destination_key(path)
      ancestor = File.expand_path(path)
      suffix = []
      until File.exist?(ancestor) || File.symlink?(ancestor)
        suffix.unshift(File.basename(ancestor))
        ancestor = File.dirname(ancestor)
      end
      resolved = File.join(File.realpath(ancestor), *suffix)
      return resolved unless File.file?(resolved)

      stat = File.stat(resolved)
      [stat.dev, stat.ino]
    end
    private_class_method :destination_key
  end

  def self.batch(inputs, to:, jobs: 1, force: false, **save_options, &block)
    raise ArgumentError, "a transformation block is required" unless block

    Batch.run(inputs, to:, jobs:, force:) do |input, output|
      pipeline = block.call(Retouch.open(input))
      raise TypeError, "batch block must return a Retouch::Pipeline" unless pipeline.is_a?(Pipeline)

      pipeline.save(output, **save_options)
    end
  end
end
