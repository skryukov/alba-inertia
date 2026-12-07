# frozen_string_literal: true

require_relative "scroll_options"
require_relative "cache_options"
require_relative "native_prop_type"

module Alba
  module Inertia
    # Compile a class-level declaration once. Only the record and the field reader
    # belong to a visit.
    class PropDeclaration
      ONCE_KEYS = %i[once key expires_in fresh].freeze
      class << self
        def compile(options)
          options = snapshot(options)
          kind = prop_type(options)
          return new(options) { |_record, read| ordinary_value(read) } unless kind

          DEFINITIONS.fetch(kind).call(kind, options)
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

        def scroll(_kind, options)
          scroll = ScrollOptions.new(options)
          new(options, optional: scroll.deferred?) { |record, read| ::InertiaRails.scroll(**scroll.for(record), &read) }
        end

        def live(kind, options)
          source = stream_source(options.fetch(kind))
          new(options, lazy: true) do |record, read|
            stream = source.call(record)
            stream.nil? ? read.call : ::InertiaRails.live(stream, throttle: options[:throttle], &read)
          end
        end

        def stream_source(source)
          return ->(record) { record.is_a?(Hash) ? record[source] : record&.public_send(source) } if source.is_a?(Symbol)
          return source if source.respond_to?(:call)

          raise ArgumentError, "live: requires a symbol or callable"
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

      DEFINITIONS = {
        optional: NativePropType.new(:cache, *ONCE_KEYS, optional_on_first_load: true),
        once: NativePropType.new(*ONCE_KEYS),
        scroll: method(:scroll),
        defer: NativePropType.new(:group, :deep_merge, :merge, :match_on, :cache, *ONCE_KEYS, optional_on_first_load: true),
        merge: NativePropType.new(:match_on, :append, :prepend, *ONCE_KEYS),
        always: NativePropType.new,
        cache: CacheOptions,
        live: method(:live)
      }.freeze
      TYPES = DEFINITIONS.keys.freeze
      SCROLL_KEYS = (TYPES | ScrollOptions::KEYS).freeze
      private_constant :DEFINITIONS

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
