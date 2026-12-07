# frozen_string_literal: true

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
        # The declaration is shared by all instances of this resource.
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
          declaration = PropDeclaration.compile(options)
          @inertia_declarations = inertia_declarations.merge(name.to_sym => declaration).freeze
          if respond_to?(:typelize) && declaration.optional_on_first_load?
            typelize(name.to_sym => [optional: true])
          end
        end

        def inertia_metadata
          inertia_declarations.transform_values(&:options).freeze
        end

        def inertia_declarations
          @inertia_declarations ||= if superclass.respond_to?(:inertia_declarations)
            superclass.inertia_declarations
          else
            {}.freeze
          end
        end

        private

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
            # inertia: [:optional, :defer] => { optional: true, defer: true }
            value.index_with(true)
          when Hash
            # inertia: { defer: true } or { defer: { merge: true } } => unchanged
            value
          else
            {}
          end
        end
      end

      def to_inertia
        return inertia_attributes(object) unless Alba.collection?(object)
        return object.map { |item| inertia_attributes(item) }.to_a unless @_collection_key

        object.to_h do |item|
          [Alba.regularize_key(item.public_send(@_collection_key)), inertia_attributes(item)]
        end
      end

      private

      def inertia_attributes(item)
        declarations = self.class.inertia_declarations
        read_attribute = method(:fetch_attribute)

        self.class._attributes.to_h do |name, attribute|
          declaration = declarations.fetch(name, PropDeclaration::PLAIN)
          read = -> { read_attribute.call(item, name, attribute) }
          [transform_key(name), declaration.build(item, &read)]
        end
      end
    end
  end
end
