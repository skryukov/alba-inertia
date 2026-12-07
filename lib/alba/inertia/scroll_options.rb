# frozen_string_literal: true

module Alba
  module Inertia
    class ScrollOptions
      KEYS = %i[defer group wrapper page_name previous_page next_page current_page].freeze

      def initialize(options)
        scroll = options.fetch(:scroll)
        @keywords = options.slice(*KEYS)
        if scroll.is_a?(Hash)
          scroll.assert_valid_keys(:scroll, *KEYS)
          @source = scroll[:scroll]
          nested = scroll.slice(*KEYS)
          @keywords.merge!(nested) do |key, outer, inner|
            raise ArgumentError, "Conflicting scroll option: #{key.inspect}" unless outer == inner
            inner
          end
        elsif scroll == true || scroll.is_a?(Symbol) || scroll.respond_to?(:call)
          @source = scroll
        else
          raise ArgumentError, "Invalid scroll option. Expected Symbol, callable, Hash, or true."
        end
        if @keywords[:defer] && @keywords[:defer] != true
          raise ArgumentError, "scroll: defer must be a boolean"
        end
      end

      def deferred?
        !!@keywords[:defer]
      end

      def for(record)
        @keywords.merge(metadata: metadata_for(record))
      end

      private

      def metadata_for(record)
        case @source
        when true then detect_metadata(record)
        when Symbol then read(record, @source)
        else @source.respond_to?(:call) ? @source.call(record) : @source
        end
      end

      def read(record, key)
        if record.respond_to?(:[])
          # Preserve the index-first lookup for records that expose both interfaces.
          begin
            return record[key]
          rescue IndexError, NameError, TypeError
            # Integer-only indices and unknown struct members can still have an accessor.
          end
        end
        record.public_send(key) if record.respond_to?(key)
      end

      def detect_metadata(record)
        metadata = read(record, :scroll_meta) || read(record, :pagy)
        return metadata if metadata
        return record if defined?(Kaminari::PageScopeMethods) && record.is_a?(Kaminari::PageScopeMethods)

        raise ArgumentError, "Unable to auto-detect pagination metadata. Please provide metadata explicitly or ensure object has 'scroll_meta', 'pagy' attributes, or is a Kaminari collection."
      end
    end
  end
end
