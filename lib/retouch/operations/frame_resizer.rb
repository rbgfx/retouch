# frozen_string_literal: true

module Retouch
  module Operations
    # Resizes the frames of an animation one after the other. Little moves in most screen recordings, so
    # it resizes only the part that changed since the last frame. The pixels are the same either way.
    class FrameResizer
      def initialize(geometry, **options)
        @geometry = geometry
        @options = options
      end

      def call(image)
        Operations.resize(image, @geometry, **@options) do |width, height, filter|
          opaque = filter.to_sym != :nearest && Kernels::WeightedSum.opaque?(image)
          output = (patch(image, width, height, filter.to_sym) if opaque && @opaque) || Operations.resample(image, width, height, filter)
          @opaque = opaque
          @image = image
          @output = output
        end
      end

      private

      # Returns nil when so much changed that the whole image takes no longer.
      def patch(image, width, height, filter)
        return unless [image.width, image.height] == [@image.width, @image.height]

        output = Tessel::Image.from_rgba(width, height, @output.bytes, metadata: image.metadata)
        changed = changed_area(image)
        return output unless changed

        @taps ||= [[image.width, width], [image.height, height]].map { |source, target| Operations.axis_weights(source, target, filter).map(&:transpose) }
        columns, rows = @taps.zip(changed).map { |taps, range| touched(taps, range) }
        return if columns.size * rows.size > width * height / 2

        parts = [columns, rows].zip(@taps).map { |range, taps| taps[range] }
        left, top, right, bottom = parts.map { |taps| taps.flat_map(&:first).minmax }.transpose.flatten
        across, down = parts.zip([left, top]).map { |taps, start| taps.map { |indices, weights| [indices.map { |index| index - start }, weights] } }
        part = image.crop(left, top, right - left + 1, bottom - top + 1)
        output.blit(Tessel::Image.from_rgba(columns.size, rows.size, Operations.resample_opaque(part, across, down).join), columns.first, rows.first, blend: :copy)
      end

      # Returns the columns and the rows that differ from the last image.
      def changed_area(image)
        size = image.width * 4
        pairs = [@image, image].map { |one| Kernels::WeightedSum.rows(one) }.transpose
        rows = pairs.each_index.reject { |y| pairs[y].first == pairs[y].last }
        return if rows.empty?

        ends = pairs.values_at(*rows).map do |old, new|
          left = (0...size).bsearch { |last| old.byteslice(0, last + 1) != new.byteslice(0, last + 1) }
          right = (1..size).bsearch { |count| old.byteslice(-count, count) != new.byteslice(-count, count) }
          [left / 4, (size - right) / 4]
        end
        [ends.map(&:first).min..ends.map(&:last).max, rows.first..rows.last]
      end

      # Returns the output positions that read one of these source positions.
      def touched(taps, range)
        positions = taps.each_index.select { |index| taps[index].first.first <= range.last && taps[index].first.last >= range.first }
        positions.first..positions.last
      end
    end
  end
end
