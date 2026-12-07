# frozen_string_literal: true

require_relative "attribute_projection"

module Alba
  module Inertia
    module Resource
      include AttributeProjection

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
          value = options.delete(:inertia)
          return unless value

          keywords = case value
          when Symbol then {value => true}
          when Array then value.index_with(true)
          when Hash then value
          else raise ArgumentError, "inertia: expected a Symbol, Array, or Hash, got #{value.inspect}"
          end
          inertia_prop(name, **keywords) unless keywords.empty?
        end
      end

      def to_inertia
        lazy = Alba::Inertia.config.lazy_by_default
        collection = Alba.respond_to?(:collection?) ? Alba.collection?(object) : collection?
        return project_inertia_fields(Row.new(object), lazy).props unless collection

        fields = nil
        map_inertia_collection do |item|
          fields ||= project_inertia_fields(CollectionFields.new, lazy)
          fields.row(item)
        end
      end

      private

      def map_inertia_collection
        return object.map { |item| yield item }.to_a unless @_collection_key

        object.to_h { |item| [Alba.regularize_key(item.public_send(@_collection_key)), yield(item)] }
      end
    end
  end
end
