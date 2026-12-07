# frozen_string_literal: true

require_relative "scroll_options"

module Alba
  module Inertia
    # Compile a class-level declaration once. Only the record and the field reader
    # belong to a visit.
    class PropDeclaration
      TYPES = %i[optional once scroll defer merge always cache live].freeze
      ONCE_KEYS = %i[once key expires_in fresh].freeze
      KEYWORDS = {
        optional: [:cache, *ONCE_KEYS],
        once: ONCE_KEYS,
        defer: [:group, :deep_merge, :merge, :match_on, :cache, *ONCE_KEYS],
        merge: [:match_on, :append, :prepend, *ONCE_KEYS]
      }.freeze

      class << self
        def compile(options)
          options = snapshot(options)
          if nested_live?(options) || (options.key?(:live) && options.except(:live, :throttle).any?)
            raise ArgumentError, "live: cannot be combined with other prop types"
          end
          kind = prop_type(options)
          case kind
          when :live then live(options)
          when :scroll
            scroll = ScrollOptions.new(options)
            new(options, optional: scroll.deferred?) { |record, read| ::InertiaRails.scroll(**scroll.for(record), &read) }
          when :cache
            cache(options)
          when nil
            new(options) { |_record, read| ordinary_value(read) }
          else
            native(kind, options)
          end
        end

        def ordinary_value(read)
          Alba::Inertia.config.lazy_by_default ? read : read.call
        end

        private

        def prop_type(options)
          enabled = options.keys.select { |key| TYPES.include?(key) && (options[key] || key == :live) }
          enabled.delete(:defer) if enabled.include?(:scroll) && options[:defer] == true
          if enabled.size > 1
            raise ArgumentError, "Incompatible Inertia prop types: #{enabled.map(&:inspect).join(", ")}"
          end

          kind = enabled.first
          modifiers = case kind
          when :scroll then ScrollOptions::KEYS
          when :live then [:throttle]
          else []
          end
          options.assert_valid_keys(*TYPES, *modifiers)
          kind
        end

        def live(options)
          source = options[:live]
          raise ArgumentError, "live: requires a symbol or callable" unless source.is_a?(Symbol) || source.respond_to?(:call)

          new(options, lazy: true) do |record, read|
            stream = if source.is_a?(Symbol)
              record.is_a?(Hash) ? record[source] : record&.public_send(source)
            else
              source.call(record)
            end
            stream.nil? ? read.call : ::InertiaRails.live(stream, throttle: options[:throttle], &read)
          end
        end

        def cache(options)
          settings = options[:cache]
          settings = {key: settings} unless settings.is_a?(Hash)
          validate_cache!(settings)
          key = settings[:key]
          keywords = settings.except(:key)
          new(options) { |_record, read| ::InertiaRails.cache(key, **keywords, &read) }
        end

        def validate_cache!(settings)
          raise ArgumentError, "cache: hash requires a :key" unless settings.key?(:key)
          prop_types = settings.keys & TYPES
          raise ArgumentError, "Unsupported prop types inside cache: #{prop_types.inspect}" if prop_types.any?
        end

        def native_keywords(kind, settings)
          unless settings == true || settings.is_a?(Hash)
            raise ArgumentError, "#{kind}: expected true or an options hash"
          end
          keywords = settings.is_a?(Hash) ? settings : {}
          keywords.assert_valid_keys(*KEYWORDS.fetch(kind, []))
          validate_cache!(keywords[:cache]) if keywords[:cache].is_a?(Hash)
          %i[once merge deep_merge].each do |flag|
            if keywords[flag] && keywords[flag] != true
              raise ArgumentError, "#{kind}: #{flag} must be a boolean"
            end
          end
          keywords
        end

        def native(kind, options)
          keywords = native_keywords(kind, options[kind])
          fresh = keywords[:fresh]
          optional = kind == :optional || kind == :defer
          mutable_match = keywords[:match_on].is_a?(Array)
          unless fresh.respond_to?(:call) || keywords[:cache].is_a?(Hash) || mutable_match
            return new(options, optional: optional) { |_record, read| ::InertiaRails.public_send(kind, **keywords, &read) }
          end

          new(options, optional: optional, lazy: fresh.respond_to?(:call)) do |record, read|
            args = keywords.dup
            # The adapter consumes :key from the cache hash.
            args[:cache] = args[:cache].dup if args[:cache].is_a?(Hash)
            args[:match_on] = args[:match_on].dup if mutable_match
            args[:fresh] = fresh.call(record) if fresh.respond_to?(:call)
            ::InertiaRails.public_send(kind, **args, &read)
          end
        end

        def nested_live?(options)
          TYPES.any? do |type|
            nested = options[type]
            nested.is_a?(Hash) && (nested.key?(:live) || nested_live?(nested))
          end
        end

        # Own the option containers. Callables and record objects keep their identity.
        def snapshot(value)
          case value
          when Hash then value.transform_values { |v| snapshot(v) }.freeze
          when Array then value.map { |v| snapshot(v) }.freeze
          when String then value.dup.freeze
          else value
          end
        end
      end

      attr_reader :options

      def initialize(options, optional: false, lazy: false, &wrap)
        @options = options
        @optional = optional
        @lazy = lazy
        @wrap = wrap
        freeze
      end

      def optional_on_first_load?
        @optional
      end

      def build(record, &read)
        return @wrap.call(record, read) unless @lazy

        # Inertia evaluates the returned closure with the controller as self.
        wrap = @wrap
        self.class.ordinary_value(-> { wrap.call(record, read) })
      end
    end
  end
end
