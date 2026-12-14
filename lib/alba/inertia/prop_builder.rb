# frozen_string_literal: true

module Alba
  module Inertia
    class PropBuilder
      ONCE_KEYS = %i[once key expires_in fresh]
      MERGE_KEYS = %i[match_on append prepend] + ONCE_KEYS
      DEFER_KEYS = %i[group rescue deep_merge merge cache] + MERGE_KEYS

      class << self
        def build(evaluation_block, options, object = nil)
          if options[:optional]
            wrap_optional(evaluation_block, options[:optional], object)
          elsif options[:once]
            wrap_once(evaluation_block, options[:once], object)
          elsif options.key?(:live)
            wrap_live(evaluation_block, options, object)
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
            Alba::Inertia.config.lazy_by_default ? evaluation_block : evaluation_block.call
          end
        end

        private

        def wrap_live(read, options, object)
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
          Alba::Inertia.config.lazy_by_default ? resolve : resolve.call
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

        def merge_options(opts, keys)
          options = opts.slice(*keys)
          # Inertia adds paths to match_on when append or prepend is a hash.
          options[:match_on] = options[:match_on].dup if options[:match_on].is_a?(Array)
          options
        end

        def wrap_defer(value_block, opts, _object)
          if opts.is_a?(Hash)
            options = merge_options(opts, DEFER_KEYS)
            options[:cache] = options[:cache].dup if options[:cache].is_a?(Hash)

            ::InertiaRails.defer(**options, &value_block)
          else
            ::InertiaRails.defer(&value_block)
          end
        end

        def wrap_merge(value_block, opts, _object)
          if opts.is_a?(Hash)
            options = merge_options(opts, MERGE_KEYS)
            ::InertiaRails.merge(**options, &value_block)
          else
            ::InertiaRails.merge(&value_block)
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
