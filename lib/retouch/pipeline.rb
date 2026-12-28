# frozen_string_literal: true

module Retouch
  class Pipeline
    OPERATIONS = %i[
      resize thumbnail crop flip flop rotate perspective pad extend border trim
      grayscale invert brightness contrast gamma levels normalize threshold saturate hue colorblind sepia tint opacity transparent quantize
      blur sharpen pixelate normalmap spotlight overlay watermark text rect ellipse arrow badge round shadow background
    ].freeze
    EXAMPLES = { resize: '"800x600"', thumbnail: '"800x600"', crop: '"800x600+20+10"' }.freeze
    private_constant :EXAMPLES

    # Ruby can be started without did_you_mean.
    def self.unknown_operation(name, operations = OPERATIONS)
      closest = DidYouMean::SpellChecker.new(dictionary: operations).correct(name).first if defined?(DidYouMean::SpellChecker)
      "unknown operation: #{name}#{" (did you mean #{closest}?)" if closest}"
    end

    def initialize(image, operations = [])
      raise TypeError, "image must be a Tessel::Image" unless image.is_a?(Tessel::Image)

      @source = image.dup
      @operations = operations.freeze
    end

    def to_image
      result = @operations.reduce(@source.dup) do |image, (name, args, options)|
        args = args.dup
        Operations.apply(image, name, *args, **options)
      end
      result.icc_profile = @source.icc_profile if result.respond_to?(:icc_profile)
      result
    end

    def info = Operations.info(to_image)

    def palette(**options) = Operations.palette(to_image, **options)

    def save(path, **options)
      ImageIO.write(to_image, String(path), **options)
    end

    # Every object has an extend that adds modules, so method_missing never sees this operation.
    def extend(*args, **options)
      args.first.is_a?(Module) ? super(*args) : method_missing(:extend, *args, **options)
    end

    def method_missing(name, *args, **options, &block)
      return super if block || !OPERATIONS.include?(name)

      check(name, args, options)
      self.class.new(@source, @operations + [[name, args, options]])
    end

    def respond_to_missing?(name, include_private = false)
      OPERATIONS.include?(name) || super
    end

    private

    # Operations run later, so without this a mistake would only show when the image is saved.
    def check(name, args, options)
      parameters = Operations.method(name).parameters.drop(1).group_by(&:first).transform_values { |list| list.map(&:last) }
      required = parameters.fetch(:req, []).length
      most = parameters.key?(:rest) ? Float::INFINITY : required + parameters.fetch(:opt, []).length
      known = parameters.values_at(:key, :keyreq).compact.flatten
      hint = " (options: #{known.map { |option| "#{option}:" }.join(", ")})" if known.any?
      unless args.length.between?(required, most)
        expected = [required, most].uniq.join("..")
        raise ArgumentError, "wrong number of arguments for #{name}: given #{args.length}, expected #{expected}#{", such as #{EXAMPLES[name]}" if EXAMPLES.key?(name)}#{hint}"
      end
      unknown = parameters.key?(:keyrest) ? [] : options.keys - known
      raise ArgumentError, "unknown option for #{name}: #{unknown.first}:#{hint}" if unknown.any?
    end
  end
end
