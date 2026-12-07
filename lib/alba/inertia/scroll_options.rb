# frozen_string_literal: true

module Alba
  module Inertia
    class ScrollOptions
      KEYS = %i[defer group wrapper page_name previous_page next_page current_page].freeze

      def initialize(options)
        scroll = options.fetch(:scroll)
        if scroll.is_a?(Hash)
          @source = scroll[:scroll]
          @keywords = scroll.slice(*KEYS)
        else
          unless scroll == true || scroll.is_a?(Symbol) || scroll.is_a?(Proc)
            raise ArgumentError, "Invalid scroll option. Expected Symbol, Proc, Hash, or true."
          end
          @source = scroll
          @keywords = options.slice(:defer, :group)
        end
      end

      def for(record)
        @keywords.merge(metadata: metadata_for(record))
      end

      private

      def metadata_for(record)
        case @source
        when true then detect_metadata(record)
        when Symbol then read(record, @source)
        when Proc then @source.call(record)
        else @source
        end
      end

      def read(record, key)
        if record.respond_to?(:[])
          record[key]
        elsif record.respond_to?(key)
          record.public_send(key)
        end
      rescue
        nil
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
