# frozen_string_literal: true

require_relative "scroll_options"

module Alba
  module Inertia
    # Compile a class-level declaration once. Only the record and the field reader
    # belong to a visit.
    class PropDeclaration
      PRECEDENCE = %i[optional once scroll defer merge always cache].freeze
      ONCE_KEYS = %i[once key expires_in fresh].freeze
      KEYWORDS = {
        optional: [:cache, *ONCE_KEYS],
        once: ONCE_KEYS,
        defer: [:group, :deep_merge, :merge, :match_on, :cache, *ONCE_KEYS],
        merge: [:match_on, *ONCE_KEYS]
      }.freeze

      class << self
        def compile(options)
          options = snapshot(options)
          if nested_live?(options) || (options.key?(:live) && options.except(:live, :throttle).any?)
            raise ArgumentError, "live: cannot be combined with other prop types"
          end
          return live(options) if options.key?(:live)

          # The order matters for existing declarations such as [:optional, :defer].
          kind = PRECEDENCE.find { |type| options[type] }
          case kind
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
          raise ArgumentError, "cache: hash requires a :key" unless settings.key?(:key)
          key = settings[:key]
          keywords = settings.except(:key)
          new(options) { |_record, read| ::InertiaRails.cache(key, **keywords, &read) }
        end

        def native(kind, options)
          settings = options[kind]
          keywords = settings.is_a?(Hash) ? settings.slice(*KEYWORDS.fetch(kind, [])) : {}
          fresh = keywords[:fresh]
          new(options, optional: %i[optional defer].include?(kind), lazy: fresh.respond_to?(:call)) do |record, read|
            args = keywords.dup
            # The adapter consumes :key from the cache hash.
            args[:cache] = args[:cache].dup if args[:cache].is_a?(Hash)
            args[:fresh] = fresh.call(record) if fresh.respond_to?(:call)
            ::InertiaRails.public_send(kind, **args, &read)
          end
        end

        def nested_live?(options)
          PRECEDENCE.any? do |type|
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

      PLAIN = compile({})
    end
  end
end
