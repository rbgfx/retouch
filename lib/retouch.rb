# frozen_string_literal: true

require "tessel"
require "fileutils"
require_relative "retouch/version"
require_relative "retouch/geometry"
require_relative "retouch/gravity"
require_relative "retouch/operations"
require_relative "retouch/pipeline"
require_relative "retouch/io"
require_relative "retouch/kernels/lut"
require_relative "retouch/kernels/weighted_sum"
require_relative "retouch/kernels/convolve"
require_relative "retouch/kernels/color"
require_relative "retouch/operations/color"
require_relative "retouch/operations/filter"
require_relative "retouch/operations/draw"
require_relative "retouch/operations/multiple"
require_relative "retouch/batch"
require_relative "retouch/cli"

module Retouch
  class Error < StandardError; end

  def self.open(path)
    Pipeline.new(ImageIO.read(path))
  end

  def self.from_image(image)
    Pipeline.new(image)
  end

  # Montage and append take paths, globs, pipelines, and Tessel images, and keep their order.
  def self.montage(sources, labels: nil, **options)
    sources = expand_sources(sources)
    labels = sources.map.with_index { |source, index| source.is_a?(String) ? File.basename(source) : index } if labels == true
    from_image(Operations.montage(load_images(sources), labels:, **options))
  end

  def self.append(sources, **options)
    from_image(Operations.append(load_images(expand_sources(sources)), **options))
  end

  def self.expand_sources(sources)
    (sources.is_a?(Array) ? sources : [sources]).flat_map do |source|
      next [source] if source.is_a?(Tessel::Image) || source.is_a?(Pipeline)

      Batch.glob?(source) ? Dir.glob(String(source)) : [String(source)]
    end
  end
  private_class_method :expand_sources

  def self.load_images(sources)
    raise Error, "no input files matched" if sources.empty?

    sources.map do |source|
      case source
      when String then ImageIO.read(source)
      when Pipeline then source.to_image
      else source
      end
    end
  end
  private_class_method :load_images

  def self.open_gif(path, frame: :all, **limits)
    result = Operations.open_gif(path, frame:, **limits)
    frame == :all ? result : Pipeline.new(result)
  end
end
