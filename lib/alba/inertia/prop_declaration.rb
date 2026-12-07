# frozen_string_literal: true

require_relative "scroll_options"

module Alba
  module Inertia
    # Compile a class-level declaration once. Only the record and the field reader
    # belong to a visit.
    class PropDeclaration
      ONCE_KEYS = %i[once key expires_in fresh].freeze
      DEFINITIONS = {
        optional: {accepts: [:cache, *ONCE_KEYS], optional_on_first_load: true},
        once: {accepts: ONCE_KEYS},
        scroll: {builder: :scroll},
        defer: {accepts: [:group, :deep_merge, :merge, :match_on, :cache, *ONCE_KEYS], optional_on_first_load: true},
        merge: {accepts: [:match_on, :append, :prepend, *ONCE_KEYS]},
        always: {},
        cache: {builder: :cache},
        live: {builder: :live}
      }.freeze
      TYPES = DEFINITIONS.keys.freeze
      SCROLL_KEYS = (TYPES | ScrollOptions::KEYS).freeze
      private_constant :DEFINITIONS

      class << self
        def compile(options)
          options = snapshot(options)
          kind = prop_type(options)
          return new(options) { |_record, read| ordinary_value(read) } unless kind

          definition = DEFINITIONS.fetch(kind)
          return send(definition[:builder], options) if definition.key?(:builder)

          native(kind, options, **definition)
        end

        def ordinary_value(read)
          Alba::Inertia.config.lazy_by_default ? read : read.call
        end

        private

        def prop_type(options)
          if options.key?(:live)
            return :live if options.except(:live, :throttle).empty?
            raise ArgumentError, "live: cannot be combined with other prop types"
          end

          allowed = options[:scroll] ? SCROLL_KEYS : TYPES
          options.assert_valid_keys(*allowed)
          enabled = TYPES.select { |type| options[type] }
          # Scroll owns its defer modifier, including its validation.
          enabled.delete(:defer) if options[:scroll]
          return enabled.first if enabled.size <= 1

          raise ArgumentError, "Incompatible Inertia prop types: #{enabled.map(&:inspect).join(", ")}"
        end

        def scroll(options)
          scroll = ScrollOptions.new(options)
          new(options, optional: scroll.deferred?) { |record, read| ::InertiaRails.scroll(**scroll.for(record), &read) }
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
          prop_types = settings.keys & TYPES
          raise ArgumentError, "Unsupported prop types inside cache: #{prop_types.inspect}" if prop_types.any?
          raise ArgumentError, "cache: hash requires a :key" unless settings.key?(:key)
        end

        def native_keywords(kind, settings, accepts)
          return {} if settings == true
          raise ArgumentError, "#{kind}: expected true or an options hash" unless settings.is_a?(Hash)

          settings.assert_valid_keys(*accepts)
          validate_cache!(settings[:cache]) if settings[:cache].is_a?(Hash)
          %i[once merge deep_merge].each do |flag|
            if settings[flag] && settings[flag] != true
              raise ArgumentError, "#{kind}: #{flag} must be a boolean"
            end
          end
          settings
        end

        def native(kind, options, accepts: [], optional_on_first_load: false)
          keywords = native_keywords(kind, options.fetch(kind), accepts)
          fresh = keywords[:fresh]
          mutable_match = keywords[:match_on].is_a?(Array)
          unless fresh.respond_to?(:call) || keywords[:cache].is_a?(Hash) || mutable_match
            return new(options, optional: optional_on_first_load) { |_record, read| ::InertiaRails.public_send(kind, **keywords, &read) }
          end

          new(options, optional: optional_on_first_load, lazy: fresh.respond_to?(:call)) do |record, read|
            args = keywords.dup
            # The adapter consumes :key from the cache hash.
            args[:cache] = args[:cache].dup if args[:cache].is_a?(Hash)
            args[:match_on] = args[:match_on].dup if mutable_match
            args[:fresh] = fresh.call(record) if fresh.respond_to?(:call)
            ::InertiaRails.public_send(kind, **args, &read)
          end
        end

        # Own the option containers. Callables and record objects keep their identity.
        def snapshot(value)
          case value
          when Hash then value.transform_values { |v| snapshot(v) }.freeze
          when Array then value.map { |v| snapshot(v) }.freeze
          when String then value.frozen? ? value : value.dup.freeze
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
