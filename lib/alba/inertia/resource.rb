# frozen_string_literal: true

require "active_support/core_ext/hash/keys"

module Alba
  module Inertia
    module Resource
      def self.included(base)
        base.extend(ClassMethods)
      end

      def self.extended(base)
        base.include(self)
      end

      module ClassMethods
        # Override Alba's attribute method to support inertia: option
        #
        # @example
        #   attribute :stats, inertia: :optional do |object|
        #     expensive_calc(object)
        #   end
        #
        #   attribute :data, inertia: { defer: true } do |object|
        #     object.data
        #   end
        def attribute(name, **options, &block)
          extract_inertia_metadata(name, options)
          super
        end

        # Override Alba's association method to support inertia: option
        #
        # @example
        #   has_many :courses, serializer: CourseResource, inertia: { defer: true }
        #   has_one :instructor, serializer: AuthorResource, inertia: :optional
        #   has_many :items, serializer: ItemResource, key: :products, inertia: :optional
        def association(name, condition = nil, **options, &block)
          key = options[:key] || name
          extract_inertia_metadata(key, options)
          super
        end
        alias_method :one, :association
        alias_method :many, :association
        alias_method :has_one, :association
        alias_method :has_many, :association

        # Mark an attribute or association to be wrapped with Inertia props.
        # This does NOT change the attribute definition itself - it only stores metadata
        # that will be used when .to_inertia is called.
        #
        # @example Mark existing association as optional
        #   has_many :courses, serializer: CourseResource
        #   inertia_prop :courses, optional: true
        #
        # @example Defer with merge option
        #   inertia_prop :stats, defer: { merge: true, group: 'analytics' }
        #
        # @example Merge with custom options
        #   inertia_prop :metadata, merge: { match_on: :id, prepend: 'meta_' }
        def inertia_prop(name, **options)
          validate_inertia_options(options)
          inertia_metadata[name.to_sym] = options.freeze
          auto_typelize_from_inertia(name, options)
        end

        def inertia_metadata
          @inertia_metadata ||= begin
            metadata = {}
            if superclass.respond_to?(:inertia_metadata) && superclass != Alba::Resource
              parent_metadata = superclass.inertia_metadata
              metadata.merge!(parent_metadata) unless parent_metadata.empty?
            end
            metadata
          end
        end

        private

        def validate_inertia_options(options)
          if options.key?(:live)
            validate_live_prop(options)
            options = options.except(:live, :throttle)
          end

          types = %i[optional once scroll defer merge always cache]
          modifiers = options[:scroll] ? %i[group wrapper] : []
          options.assert_valid_keys(*types, *modifiers)
          types.delete(:defer) if options[:scroll] # Scroll handles its own defer flag.
          active = types.select { |type| options[type] }
          raise ArgumentError, "Conflicting Inertia prop types: #{active.join(", ")}" if active.size > 1
          settings = options[active.first]
          if settings.is_a?(Hash) && (settings.key?(:live) || settings.key?(:throttle))
            raise ArgumentError, "Declare live: and throttle: as top-level Inertia options"
          end
        end

        def validate_live_prop(options)
          raise ArgumentError, "live: requires inertia_rails 3.24 or newer" unless ::InertiaRails.respond_to?(:live)
          defer = options[:defer]
          if options[:scroll] || options[:merge] || (defer.is_a?(Hash) && (defer[:merge] || defer[:deep_merge]))
            raise ArgumentError, "live: cannot be combined with merge or scroll"
          end
          source = options[:live]
          raise ArgumentError, "live: requires a symbol or callable" unless source.is_a?(Symbol) || source.respond_to?(:call)
        end

        def extract_inertia_metadata(name, options)
          return unless options.key?(:inertia)

          inertia_opts = parse_inertia_option(options.delete(:inertia))
          inertia_prop(name, **inertia_opts) if inertia_opts.present?
        end

        def parse_inertia_option(value)
          case value
          when Symbol
            # inertia: :optional => { optional: true }
            {value => true}
          when Array
            # inertia: [:scroll, :defer] => { scroll: true, defer: true }
            value.each_with_object({}) { |key, hash| hash[key] = true }
          when Hash
            # inertia: { defer: true } or { defer: { merge: true } } => unchanged
            value
          else
            {}
          end
        end

        def auto_typelize_from_inertia(name, inertia_opts)
          return unless respond_to?(:typelize)

          scroll = inertia_opts[:scroll]
          deferred = inertia_opts[:defer]
          deferred = scroll.fetch(:defer, deferred) if scroll.is_a?(Hash)
          return unless inertia_opts[:optional] || deferred

          typelize(name.to_sym => [optional: true])
        end
      end

      def to_inertia
        raise ArgumentError, "Use if: instead of select to omit Inertia props" if @_select_arity
        if @_on_error == :ignore || @_on_error.is_a?(Proc)
          raise ArgumentError, "Inertia props support only on_error :raise or :nullify"
        end
        return inertia_attributes(object) unless Alba.collection?(object)

        fields = @_attributes.map { |name, body| [name, body, transform_key(name)] }
        return object.map { |item| inertia_attributes(item, fields) }.to_a unless @_collection_key

        object.to_h do |item|
          [Alba.regularize_key(item.public_send(@_collection_key)), inertia_attributes(item, fields)]
        end
      end

      private

      def inertia_attributes(item, fields = @_attributes)
        metadata = self.class.inertia_metadata
        lazy = Alba::Inertia.config.lazy_by_default
        props = {}
        fields.each do |name, body, key|
          key ||= transform_key(name)
          options = metadata[name]
          if body.is_a?(Alba::ConditionalAttribute)
            raise ArgumentError, "Use a record-only if: for #{name}" if inertia_condition_requires_value?(body)
            condition = body
            body = inertia_condition_body(item, condition)
            next if body.equal?(Alba::REMOVE_KEY)
            if body.nil? && options
              # Keep the loading policy but never subscribe or reuse an earlier value.
              options = options.except(:live, :throttle, :cache, :once).transform_values do |value|
                value.is_a?(Hash) ? value.except(:cache, :once) : value
              end
            end
          end
          next if body.is_a?(Alba::Association) && !check_within(body.name.to_sym)

          if !lazy && !options
            value = inertia_value(item, key, body, condition)
            props[key] = value unless value.equal?(Alba::REMOVE_KEY)
          else
            read = build_evaluation_block(item, key, body, condition)
            props[key] = options ? PropBuilder.build(read, options, item) : read
          end
        end
        props
      end

      def build_evaluation_block(item, key, body, condition)
        resource = self # Inertia runs the block in the controller context.
        -> { resource.__send__(:inertia_value, item, key, body, condition, lazy: true) }
      end

      def inertia_condition_requires_value?(attribute)
        condition = attribute.instance_variable_get(:@condition)
        condition.is_a?(Proc) && condition.arity >= 2
      end

      def inertia_condition_body(item, condition)
        condition.with_passing_condition(resource: self, object: item) { |body| body }
      rescue Alba::Error, FrozenError, TypeError
        raise
      rescue
        raise unless @_on_error == :nullify
        nil
      end

      def inertia_value(item, key, body, condition, lazy: false)
        return if body.nil? # Nullified predicate failure
        value = fetch_attribute(item, key, body)
        # Alba applies on_nil to both the body and its enclosing condition.
        value = instance_exec(item, key, condition, &nil_handler) if condition && value.nil? && nil_handler
      rescue Alba::Error, FrozenError, TypeError
        raise
      rescue
        raise unless @_on_error == :nullify
        nil
      else
        if lazy && value.equal?(Alba::REMOVE_KEY)
          raise ArgumentError, "A lazy prop returned REMOVE_KEY. Use if: to omit #{key}."
        end
        value
      end
    end
  end
end
