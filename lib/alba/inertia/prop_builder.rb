# frozen_string_literal: true

module Alba
  module Inertia
    class PropBuilder
      ONCE_KEYS = %i[once key expires_in fresh]

      class << self
        def build(evaluation_block, options, object = nil)
          if options.key?(:live)
            raise ArgumentError, "live: cannot be combined with other prop types" unless options.except(:live, :throttle).empty?
            stream = resolve_live_stream(options[:live], object)
            return default_value(evaluation_block) if stream.nil?

            ::InertiaRails.live(stream, throttle: options[:throttle], &evaluation_block)
          elsif options[:optional]
            wrap_optional(evaluation_block, options[:optional], object)
          elsif options[:once]
            wrap_once(evaluation_block, options[:once], object)
          elsif options[:scroll]
            ::InertiaRails.scroll(**ScrollOptions.new(options).for(object), &evaluation_block)
          elsif options[:defer]
            wrap_defer(evaluation_block, options[:defer], object)
          elsif options[:merge]
            wrap_merge(evaluation_block, options[:merge], object)
          elsif options[:always]
            wrap_always(evaluation_block, options[:always], object)
          elsif options[:cache]
            wrap_cache(evaluation_block, options[:cache], object)
          else
            default_value(evaluation_block)
          end
        end

        private

        def default_value(block)
          Alba::Inertia.config.lazy_by_default ? block : block.call
        end

        def resolve_live_stream(source, object)
          if source.is_a?(Symbol)
            object.is_a?(Hash) ? object[source] : object&.public_send(source)
          elsif source.respond_to?(:call)
            source.call(object)
          else
            raise ArgumentError, "live: requires a symbol or callable"
          end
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
            options = opts.slice(:cache, *ONCE_KEYS)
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
            options = opts.slice(:group, :deep_merge, :merge, :match_on, :cache, *ONCE_KEYS)
            options[:cache] = options[:cache].dup if options[:cache].is_a?(Hash)

            ::InertiaRails.defer(**options, &value_block)
          else
            ::InertiaRails.defer(&value_block)
          end
        end

        def wrap_merge(value_block, opts, _object)
          if opts.is_a?(Hash)
            options = opts.slice(:match_on, *ONCE_KEYS)
            ::InertiaRails.merge(**options, &value_block)
          else
            ::InertiaRails.merge(&value_block)
          end
        end
      end
    end
  end
end
