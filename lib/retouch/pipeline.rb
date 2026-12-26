# frozen_string_literal: true

module Retouch
  class Pipeline
    OPERATIONS = %i[
      resize thumbnail crop flip flop rotate pad extend border trim
      grayscale invert brightness contrast gamma levels normalize threshold saturate hue tint opacity transparent quantize
      blur sharpen pixelate spotlight overlay watermark text rect arrow round shadow background
    ].freeze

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

    def save(path, **options)
      ImageIO.write(to_image, String(path), **options)
    end

    # Every object has an extend that adds modules, so method_missing never sees this operation.
    def extend(*args, **options)
      args.first.is_a?(Module) ? super(*args) : method_missing(:extend, *args, **options)
    end

    def method_missing(name, *args, **options, &block)
      return super if block || !OPERATIONS.include?(name)

      self.class.new(@source, @operations + [[name, args, options]])
    end

    def respond_to_missing?(name, include_private = false)
      OPERATIONS.include?(name) || super
    end
  end
end
