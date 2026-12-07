# frozen_string_literal: true

module Alba
  module Inertia
    # An Inertia Rails factory with a known keyword signature.
    class NativePropType
      def initialize(*keywords, optional_on_first_load: false)
        @keywords = keywords.freeze
        @optional = optional_on_first_load
        freeze
      end

      def call(kind, options)
        keywords = validate(kind, options.fetch(kind))
        lazy = keywords[:fresh].respond_to?(:call)
        per_record = lazy || keywords[:cache].is_a?(Hash) || keywords[:match_on].is_a?(Array)
        PropDeclaration.new(options, optional: @optional, lazy: lazy) do |record, read|
          args = per_record ? keywords_for(record, keywords) : keywords
          ::InertiaRails.public_send(kind, **args, &read)
        end
      end

      private

      def validate(kind, settings)
        return {} if settings == true
        raise ArgumentError, "#{kind}: expected true or an options hash" unless settings.is_a?(Hash)

        settings.assert_valid_keys(*@keywords)
        CacheOptions.validate!(settings[:cache]) if settings[:cache].is_a?(Hash)
        %i[once merge deep_merge].each do |flag|
          if settings[flag] && settings[flag] != true
            raise ArgumentError, "#{kind}: #{flag} must be a boolean"
          end
        end
        settings
      end

      def keywords_for(record, keywords)
        args = keywords.dup
        # Inertia consumes the cache key and appends to array match conditions.
        args[:cache] = args[:cache].dup if args[:cache].is_a?(Hash)
        args[:match_on] = args[:match_on].dup if args[:match_on].is_a?(Array)
        args[:fresh] = args[:fresh].call(record) if args[:fresh].respond_to?(:call)
        args
      end
    end
  end
end
