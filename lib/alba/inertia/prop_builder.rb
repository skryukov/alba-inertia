# frozen_string_literal: true

module Alba
  module Inertia
    class PropBuilder
      ONCE_KEYS = %i[once key expires_in fresh].freeze
      SCROLL_KEYS = %i[defer group wrapper page_name previous_page next_page current_page].freeze
      OPTIONS = {
        optional: [:cache, *ONCE_KEYS],
        once: ONCE_KEYS,
        defer: [:group, :deep_merge, :merge, :match_on, :cache, *ONCE_KEYS],
        merge: [:match_on, :append, :prepend, *ONCE_KEYS],
        always: [],
        scroll: [:scroll, *SCROLL_KEYS],
        cache: nil # Rails cache stores accept their own keywords.
      }.freeze

      # Called at declaration time, before the resource stores any metadata.
      def self.validate!(options)
        return validate_live_prop(options) if options.key?(:live)

        allowed = OPTIONS.keys
        allowed |= SCROLL_KEYS if options[:scroll]
        options.assert_valid_keys(*allowed)
        types = OPTIONS.keys.select { |type| options[type] }
        types.delete(:defer) if options[:scroll] # Scroll handles its own defer modifier.
        if types.size > 1
          raise ArgumentError, "Incompatible Inertia prop types: #{types.map(&:inspect).join(", ")}"
        end

        type = types.first
        return unless type
        settings = options[type]
        return validate_scroll(options) if type == :scroll
        return validate_cache(settings) if type == :cache
        return if settings == true
        raise ArgumentError, "#{type}: expected true or an options hash" unless settings.is_a?(Hash)

        settings.assert_valid_keys(*OPTIONS.fetch(type))
        validate_cache(settings[:cache]) if settings[:cache]
        %i[once merge deep_merge].each do |flag|
          raise ArgumentError, "#{type}: #{flag} must be a boolean" if settings[flag] && settings[flag] != true
        end
        if settings[:merge] && settings[:deep_merge]
          raise ArgumentError, "defer: cannot enable both merge and deep_merge"
        end
      end

      class << self
        def build(evaluation_block, options, object = nil, lazy: Alba::Inertia.config.lazy_by_default)
          if options[:optional]
            wrap_optional(evaluation_block, options[:optional], object)
          elsif options[:once]
            wrap_once(evaluation_block, options[:once], object)
          elsif options.key?(:live)
            wrap_live(evaluation_block, options, object, lazy)
          elsif options[:scroll]
            wrap_scroll(evaluation_block, options[:scroll], object, options)
          elsif options[:defer]
            wrap_defer(evaluation_block, options[:defer], object)
          elsif options[:merge]
            wrap_merge(evaluation_block, options[:merge], object)
          elsif options[:always]
            wrap_always(evaluation_block, options[:always], object)
          elsif options[:cache]
            wrap_cache(evaluation_block, options[:cache], object)
          else
            lazy ? evaluation_block : evaluation_block.call
          end
        end

        private

        def validate_cache(settings)
          return unless settings.is_a?(Hash)
          types = settings.keys & [*OPTIONS.keys, :live]
          raise ArgumentError, "Unsupported prop types inside cache: #{types.inspect}" unless types.empty?
        end

        def validate_live_prop(options)
          raise ArgumentError, "live: requires inertia_rails 3.24 or newer" unless ::InertiaRails.respond_to?(:live)
          extra = options.keys - [:live, :throttle]
          raise ArgumentError, "live: cannot be combined with #{extra.map(&:inspect).join(", ")}" unless extra.empty?
          source = options[:live]
          raise ArgumentError, "live: requires a symbol or callable" unless source.is_a?(Symbol) || source.respond_to?(:call)
        end

        def validate_scroll(options)
          settings = options.slice(*SCROLL_KEYS)
          if options[:scroll].is_a?(Hash)
            options[:scroll].assert_valid_keys(*OPTIONS[:scroll])
            settings.merge!(options[:scroll]) do |key, outer, inner|
              raise ArgumentError, "Conflicting scroll option: #{key.inspect}" unless outer == inner
              inner
            end
          elsif options[:scroll] != true && !options[:scroll].is_a?(Symbol) && !options[:scroll].is_a?(Proc)
            raise ArgumentError, "scroll: expected a symbol, proc, hash or true"
          end
          raise ArgumentError, "scroll: defer must be a boolean" if settings[:defer] && settings[:defer] != true
          raise ArgumentError, "scroll: group requires defer" if settings[:group] && !settings[:defer]
        end

        def wrap_live(read, options, object, lazy)
          source = options.fetch(:live)
          # Inertia filters the closure before evaluating it in the controller.
          resolve = lambda do
            stream = if source.is_a?(Symbol)
              object.is_a?(Hash) ? object[source] : object&.public_send(source)
            else
              source.call(object)
            end
            stream.nil? ? read.call : ::InertiaRails.live(stream, throttle: options[:throttle], &read)
          end
          lazy ? resolve : resolve.call
        end

        def wrap_always(value_block, _opts, _object)
          ::InertiaRails.always(&value_block)
        end

        def wrap_cache(value_block, opts, _object)
          if opts.is_a?(Hash)
            raise ArgumentError, "cache: hash requires a :key" unless opts.key?(:key)
            ::InertiaRails.cache(opts[:key], **opts.except(:key), &value_block)
          else
            ::InertiaRails.cache(opts, &value_block)
          end
        end

        def wrap_optional(value_block, opts, _object)
          if opts.is_a?(Hash)
            options = opts.slice(*OPTIONS[:optional])
            options[:cache] = options[:cache].dup if options[:cache].is_a?(Hash)
            ::InertiaRails.optional(**options, &value_block)
          else
            ::InertiaRails.optional(&value_block)
          end
        end

        def wrap_once(value_block, opts, _object)
          if opts.is_a?(Hash)
            options = opts.slice(*ONCE_KEYS)
            ::InertiaRails.once(**options, &value_block)
          else
            ::InertiaRails.once(&value_block)
          end
        end

        def wrap_defer(value_block, opts, _object)
          if opts.is_a?(Hash)
            options = opts.slice(*OPTIONS[:defer])
            options[:cache] = options[:cache].dup if options[:cache].is_a?(Hash)

            ::InertiaRails.defer(**options, &value_block)
          else
            ::InertiaRails.defer(&value_block)
          end
        end

        def wrap_merge(value_block, opts, _object)
          if opts.is_a?(Hash)
            options = opts.slice(*OPTIONS[:merge])
            options[:match_on] = options[:match_on].dup if options[:match_on].is_a?(Array)
            ::InertiaRails.merge(**options, &value_block)
          else
            ::InertiaRails.merge(&value_block)
          end
        end

        def wrap_scroll(value_block, opts, object, all_options = {})
          extra = all_options.slice(*SCROLL_KEYS)

          case opts
          when Symbol
            # scroll: :meta => extract metadata from object[:meta] or object.meta
            metadata = extract_from_object(object, opts)
            ::InertiaRails.scroll(metadata: metadata, **extra, &value_block)
          when Proc
            # scroll: -> { |obj| obj.meta } => call proc with object
            metadata = opts.call(object)
            ::InertiaRails.scroll(metadata: metadata, **extra, &value_block)
          when Hash
            options = extra.merge(build_scroll_options(opts, object))
            ::InertiaRails.scroll(**options, &value_block)
          when TrueClass
            # scroll: true => auto-detect metadata
            metadata = auto_detect_pagination_metadata(object)
            ::InertiaRails.scroll(metadata: metadata, **extra, &value_block)
          else
            raise ArgumentError, "Invalid scroll option. Expected Symbol, Proc, Hash, or true."
          end
        end

        def build_scroll_options(opts, object)
          metadata = case opts[:scroll]
          when Symbol
            extract_from_object(object, opts[:scroll])
          when Proc
            opts[:scroll].call(object)
          else
            opts[:scroll]
          end

          {metadata: metadata}.merge(opts.slice(*SCROLL_KEYS))
        end

        def extract_from_object(object, key)
          if object.respond_to?(:[])
            object[key]
          elsif object.respond_to?(key)
            object.send(key)
          end
        rescue
          nil
        end

        def auto_detect_pagination_metadata(object)
          metadata = extract_from_object(object, :scroll_meta)
          return metadata if metadata

          metadata = extract_from_object(object, :pagy)
          return metadata if metadata

          # Check if object is a Kaminari collection
          return object if defined?(Kaminari) && object.is_a?(Kaminari::PageScopeMethods)

          # If nothing found, raise an error
          raise ArgumentError, "Unable to auto-detect pagination metadata. Please provide metadata explicitly or ensure object has 'scroll_meta', 'pagy' attributes, or is a Kaminari collection."
        end
      end
    end
  end
end
