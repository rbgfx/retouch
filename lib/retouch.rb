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
require_relative "retouch/kernels/rotate"
require_relative "retouch/kernels/perspective"
require_relative "retouch/operations/color"
require_relative "retouch/operations/filter"
require_relative "retouch/operations/draw"
require_relative "retouch/operations/multiple"
require_relative "retouch/operations/frame_resizer"
require_relative "retouch/batch"
require_relative "retouch/cli"

module Retouch
  class Error < StandardError; end

  # With thumbnail:, such as "320x240", the image is a thumbnail of the file. This is faster than
  # open(path).thumbnail("320x240") for a large JPEG photo.
  def self.open(path, thumbnail: nil)
    path = ImageIO.read(path) if path.respond_to?(:to_image)
    return Pipeline.new(path).thumbnail(thumbnail) if thumbnail && path.is_a?(Tessel::Image)

    Pipeline.new(thumbnail ? ImageIO.thumbnail(path, thumbnail) : ImageIO.read(path))
  end

  def self.from_image(image)
    Pipeline.new(image.respond_to?(:to_image) ? image.to_image : image)
  end

  # Montage and append take paths, folders, globs, pipelines, and Tessel images, and keep their order.
  # Up to jobs images are read at a time, each in its own process.
  def self.montage(sources, labels: nil, tile: nil, jobs: 1, **options)
    sources = expand_sources(sources)
    labels = sources.map.with_index { |source, index| source.is_a?(String) ? File.basename(source) : index } if labels == true
    from_image(Operations.montage(Batch.load_images(sources, tile:, jobs:), labels:, **options))
  end

  def self.append(sources, jobs: 1, **options)
    from_image(Operations.append(Batch.load_images(expand_sources(sources), jobs:), **options))
  end

  def self.expand_sources(sources)
    (sources.is_a?(Array) ? sources : [sources]).flat_map do |source|
      next [source] if source.is_a?(Tessel::Image) || source.respond_to?(:to_image)

      Batch.files(source)
    end
  end
  private_class_method :expand_sources

  def self.open_gif(path, frame: :all, **limits)
    result = Operations.open_gif(path, frame:, **limits)
    frame == :all ? result : Pipeline.new(result)
  end
end
