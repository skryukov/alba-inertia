# frozen_string_literal: true

module Alba
  module Inertia
    class PropBuilder
      ONCE_KEYS = %i[once key expires_in fresh]
      OPTIONAL_KEYS = %i[cache] + ONCE_KEYS
      MERGE_KEYS = %i[match_on append prepend] + ONCE_KEYS
      DEFER_KEYS = %i[group rescue deep_merge merge cache] + MERGE_KEYS

      EMPTY_OPTIONS = {}.freeze

      class << self
        def build(evaluation_block, options, object = nil)
          return wrap(evaluation_block, options, object) unless options.key?(:live)

          resolve_live(options, object) { |keywords| wrap(evaluation_block, options, object, keywords) }
        end

        private

        def wrap(read, options, object, live_options = EMPTY_OPTIONS)
          if options[:optional]
            ::InertiaRails.optional(**prop_options(options[:optional], OPTIONAL_KEYS), **live_options, &read)
          elsif options[:once]
            ::InertiaRails.once(**prop_options(options[:once], ONCE_KEYS), **live_options, &read)
          elsif options[:scroll]
            wrap_scroll(read, options[:scroll], object, options)
          elsif options[:defer]
            ::InertiaRails.defer(**prop_options(options[:defer], DEFER_KEYS), **live_options, &read)
          elsif options[:merge]
            ::InertiaRails.merge(**prop_options(options[:merge], MERGE_KEYS), &read)
          elsif options[:always]
            ::InertiaRails.always(**live_options, &read)
          elsif options[:cache]
            wrap_cache(read, options[:cache], live_options)
          elsif options.key?(:live)
            return read.call if live_options.empty?
            ::InertiaRails.live(live_options[:live], throttle: live_options[:throttle], &read)
          else
            Alba::Inertia.config.lazy_by_default ? read : read.call
          end
        end

        def resolve_live(options, object)
          source = options.fetch(:live)
          # Inertia filters the closure before evaluating it in the controller.
          resolve = lambda do
            stream = if source.is_a?(Symbol)
              object.is_a?(Hash) ? object[source] : object&.public_send(source)
            else
              source.call(object)
            end
            yield(stream.nil? ? EMPTY_OPTIONS : {live: stream, throttle: options[:throttle]})
          end
          # The partial filter must see AlwaysProp before it decides to skip a key.
          return resolve.call if options[:always] || !Alba::Inertia.config.lazy_by_default

          resolve
        end

        def prop_options(opts, keys)
          return EMPTY_OPTIONS unless opts.is_a?(Hash)

          options = opts.slice(*keys)
          # Inertia deletes the cache key and appends paths to match_on.
          options[:cache] = options[:cache].dup if options[:cache].is_a?(Hash)
          options[:match_on] = options[:match_on].dup if options[:match_on].is_a?(Array)
          options
        end

        def wrap_cache(value_block, opts, live_options)
          if opts.is_a?(Hash)
            raise ArgumentError, "cache: hash requires a :key" unless opts.key?(:key)
            ::InertiaRails.cache(opts[:key], **opts.except(:key), **live_options, &value_block)
          else
            ::InertiaRails.cache(opts, **live_options, &value_block)
          end
        end

        def wrap_scroll(value_block, opts, object, all_options = {})
          extra = all_options.slice(:defer, :group, :wrapper)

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
            options = extra.merge!(build_scroll_options(opts, object))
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

          {metadata: metadata}.merge(opts.slice(:defer, :group, :wrapper, :page_name, :previous_page, :next_page, :current_page))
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
