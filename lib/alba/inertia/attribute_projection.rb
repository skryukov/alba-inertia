# frozen_string_literal: true

require_relative "attribute_reading"

module Alba
  module Inertia
    module AttributeProjection
      include AttributeReading

      module LazyValue
        def self.build(_record, &read) = read
      end

      # Both targets accept the same field block. A row runs it immediately.
      # A collection keeps it to reuse for its remaining records.
      class Row
        attr_reader :props

        def initialize(record)
          @record = record
          @props = {}
        end

        def field
          yield @record, @props
        end
      end

      class CollectionFields
        def initialize
          @writers = []
        end

        def field(&writer)
          @writers << writer
        end

        def row(record)
          props = {}
          @writers.each { |write| write.call(record, props) }
          props
        end
      end

      private

      def project_inertia_fields(target, lazy)
        policy = inertia_key_policy
        if lazy && policy
          raise ArgumentError, "Alba #{policy} can change prop keys after reading values. Use lazy_by_default = false for value-dependent keys."
        end

        default = LazyValue if lazy
        declarations = self.class.inertia_declarations
        self.class._attributes.each do |name, attribute|
          prop = declarations[name]
          if policy || (!lazy && !prop && @_on_error == :nullify)
            evaluated_inertia_field(target, name, attribute, prop || default)
          elsif attribute.is_a?(Alba::ConditionalAttribute)
            conditional_inertia_field(target, name, attribute, prop || default)
          elsif !excluded_inertia_association?(attribute)
            ordinary_inertia_field(target, transform_key(name), attribute, prop, lazy)
          end
        end
        target
      end

      def ordinary_inertia_field(target, key, attribute, prop, lazy)
        if prop
          target.field { |record, props| props[key] = prop.build(record, &inertia_reader(record, key, attribute)) }
        elsif lazy
          target.field { |record, props| props[key] = inertia_reader(record, key, attribute) }
        else
          target.field do |record, props|
            value = fetch_attribute(record, key, attribute)
            props[key] = value unless value.equal?(Alba::REMOVE_KEY)
          end
        end
      end

      def evaluated_inertia_field(target, name, attribute, prop)
        target.field do |record, props|
          values = evaluated_inertia_values(record, name, attribute)
          write_inertia_values(props, record, values, prop)
        end
      end

      def conditional_inertia_field(target, name, condition, prop)
        return evaluated_inertia_field(target, name, condition, prop) if !prop || inertia_condition_needs_value?(condition)

        target.field do |record, props|
          body = condition.with_passing_condition(resource: self, object: record) { |attribute| attribute }
        rescue => error
          write_inertia_values(props, record, recovered_inertia_values(error, record, name, condition), prop)
        else
          next if body.equal?(Alba::REMOVE_KEY) || excluded_inertia_association?(body)

          key = transform_key(name)
          props[key] = prop.build(record, &inertia_reader(record, key, body, condition))
        end
      end

      def write_inertia_values(props, record, values, prop)
        return props.merge!(values) unless prop
        values.each { |key, value| props[key] = prop.build(record) { value } }
      end
    end
  end
end
