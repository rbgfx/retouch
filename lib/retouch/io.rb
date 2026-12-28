# frozen_string_literal: true

module Retouch
  module ImageIO
    # Browsers take the smaller ones for tabs, and Windows takes the largest one for the desktop.
    ICON_SIZES = [16, 32, 48, 256].freeze

    module_function

    # Images pass, also as an object with a to_image method, such as a chart of Inkplot or a sketch of Gesso.
    def read(path)
      return path if path.is_a?(Tessel::Image)
      return path.to_image if path.respond_to?(:to_image)

      signature = File.binread(path, 8).to_s
      format = if signature.start_with?(Tessel::SIGNATURE)
                 "PNG"
               elsif signature.match?(/\AP[1-6]/n)
                 %w[PPM PBM PGM][signature[1].to_i % 3]
               elsif signature.start_with?("BM")
                 "BMP"
               elsif signature.start_with?("\xFF\xD8\xFF".b)
                 "JPEG"
               elsif signature.start_with?("GIF87a", "GIF89a")
                 "GIF"
               end
      return with_format(Operations.open_gif(path, frame: 0), format) if format == "GIF"

      image = Tessel.read(path)
      # Viewers show photos turned by their Exif data. Tessel 0.4.0 and newer read it.
      with_format(image.respond_to?(:upright) ? image.upright : image, format || "unknown")
    rescue Tessel::UnsupportedError => e
      raise Error, "unsupported image format for #{path}: #{e.message}", cause: e
    end

    # Reads a large JPEG file at a part of its size, but at least twice as large as the result, so that the
    # resize still smooths it. The result is as large as one of the whole photo.
    def thumbnail(path, geometry, operation: :thumbnail, **options)
      geometry = Geometry.parse(geometry)
      if options[:filter] != :nearest && Tessel.respond_to?(:size) && File.binread(path, 3) == "\xFF\xD8\xFF".b
        size = Tessel.size(path)
        # The file tells only later whether its photo is on its side, so this is enough for both.
        sides = geometry.target_size(*size).zip(geometry.target_size(*size.reverse).reverse)
        photo = Tessel.read(path, min_size: sides.map { |side| side.max * 2 })
        size = size.reverse if photo.orientation > 4
        image = with_format(photo.upright, "JPEG")
      else
        image = read(path)
      end
      result = Operations.apply(image, operation, geometry, source: size, **options)
      result.icc_profile = image.icc_profile if image.respond_to?(:icc_profile)
      result
    rescue Tessel::UnsupportedError => e
      raise Error, "unsupported image format for #{path}: #{e.message}", cause: e
    end

    def write(image, path, level: 6, strip: false, optimize: false, quality: 90)
      raise TypeError, "image must be a Tessel::Image" unless image.is_a?(Tessel::Image)

      check_output(path)
      image = Tessel::Image.from_rgba(image.width, image.height, image.bytes) if strip
      case File.extname(path).downcase
      when ".png"
        write_png(image, path, optimize, level: Integer(level), metadata: image.metadata.except("format"))
      when ".ppm", ".pnm"
        image.write(path, binary: true)
      when ".jpg", ".jpeg"
        image.write(path, quality: Integer(quality))
      when ".ico"
        write_icon(image, path, level: Integer(level))
      else
        image.write(path)
      end
      path
    rescue ArgumentError, Tessel::Error => e
      raise Error, e.message, cause: e
    end

    # Tessel raises an error for a color type that cannot hold the pixels, or that its version does not know.
    def write_png(image, path, optimize, **options)
      color_types = optimize ? [:auto, :palette, *(:rgb if Kernels::WeightedSum.opaque?(image))] : []
      begin
        image.write(path, color_type: color_types.first || :rgba, **options)
      rescue Tessel::UnsupportedError
        color_types.shift ? retry : raise
      end
    end
    private_class_method :write_png

    # Writes the image in each size of an icon that is not larger than the image. Transparent edges make it square.
    def write_icon(image, path, **options)
      side = [image.width, image.height].max
      sizes = ICON_SIZES.select { |size| size <= side }
      sizes = [side] if sizes.empty?
      files = sizes.map do |size|
        icon = Operations.extend(Operations.thumbnail(image, "#{size}x#{size}"), size, size)
        Tessel::PNG.encode(icon, **options)
      end
      offset = 6 + (16 * files.length)
      entries = sizes.zip(files).map do |size, file|
        offset += file.bytesize
        # A size of 256 is written as 0.
        [size % 256, size % 256, 0, 0, 1, 32, file.bytesize, offset - file.bytesize].pack("C4v2V2")
      end
      File.binwrite(path, [0, 1, files.length].pack("v3") + entries.join + files.join)
    end
    private_class_method :write_icon

    def animation?(path) = %w[.gif .apng].include?(File.extname(path).downcase)

    # Only the command writes every frame of an animation.
    def check_output(path, animations: false)
      return if animations && animation?(path)

      extension = File.extname(path).downcase
      return if %w[.png .ppm .pnm .bmp .ico].include?(extension)
      return if %w[.jpg .jpeg].include?(extension) && defined?(Tessel::JPEG)
      raise Error, "JPEG files need Tessel 0.5 or newer" if %w[.jpg .jpeg].include?(extension)

      raise Error, "unsupported output format: #{extension.empty? ? "(no extension)" : extension} (use .png, .jpg, .ppm, .bmp, or .ico)"
    end

    def with_format(image, format)
      image.dup.tap { |copy| copy.metadata["format"] = format }
    end
  end
end
