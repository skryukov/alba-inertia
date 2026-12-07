# frozen_string_literal: true

module Alba
  module Inertia
    # An Inertia prop can supply its value later, but its key must already exist.
    module AttributeProjection
      private

      def each_inertia_field(lazy, fields = nil, &)
        return fields.each(&) if fields

        custom_select = defined?(@_select_arity) ? @_select_arity : method(:select).owner != Alba::Resource::InstanceMethods
        selection = custom_select || @_on_error == :ignore || @_on_error.is_a?(Proc)
        if lazy && selection
          policy = custom_select ? "select" : "on_error"
          raise ArgumentError, "Alba #{policy} can change prop keys after reading values. Use lazy_by_default = false for value-dependent keys."
        end

        declarations = self.class.inertia_declarations
        self.class._attributes.each do |name, attribute|
          declaration = declarations[name]
          if selection || (!lazy && !declaration && @_on_error == :nullify)
            yield name, attribute, declaration, :evaluate
          elsif attribute.is_a?(Alba::ConditionalAttribute)
            # Alba reads the field to supply the second predicate argument.
            predicate = attribute.instance_variable_get(:@condition)
            needs_value = (!lazy && !declaration) || (predicate.is_a?(Proc) && predicate.arity >= 2)
            rule = needs_value ? :evaluate : :condition
            yield name, attribute, declaration, rule
          elsif !excluded_association?(attribute)
            yield transform_key(name), attribute, declaration, nil
          end
        end
      end

      def inertia_attributes(item, lazy, fields = nil)
        props = {}
        each_inertia_field(lazy, fields) do |key, attribute, declaration, rule|
          case rule
          when :evaluate
            evaluated_field(item, key, attribute).each do |name, value|
              store_inertia_value(props, name, item, declaration, lazy) { value }
            end
          when :condition
            store_conditional_field(props, key, item, attribute, declaration, lazy)
          else
            if declaration
              props[key] = declaration.build(item, &inertia_reader(item, key, attribute))
            elsif lazy
              props[key] = inertia_reader(item, key, attribute)
            else
              value = fetch_attribute(item, key, attribute)
              props[key] = value unless value.equal?(Alba::REMOVE_KEY)
            end
          end
        end
        props
      end

      def excluded_association?(attribute)
        attribute.is_a?(Alba::Association) && !check_within(attribute.name.to_sym)
      end

      def store_conditional_field(props, name, item, condition, declaration, lazy)
        body = condition.with_passing_condition(resource: self, object: item) { |attribute| attribute }
      rescue => error
        recovered_field(error, item, name, condition).each do |key, value|
          store_inertia_value(props, key, item, declaration, lazy) { value }
        end
      else
        return if body.equal?(Alba::REMOVE_KEY) || excluded_association?(body)

        key = transform_key(name)
        store_inertia_value(props, key, item, declaration, lazy, &inertia_reader(item, key, body, condition))
      end

      def evaluated_field(item, name, attribute)
        entry = {}
        set_key_and_attribute_body_from(item, name, attribute, entry)
        entry
      rescue => error
        recovered_field(error, item, name, attribute)
      end

      def recovered_field(error, item, name, attribute)
        case error
        when Alba::Error, FrozenError, TypeError then raise error
        end

        entry = {}
        handle_error(error, item, name, attribute, entry)
        entry.delete(Alba::REMOVE_KEY)
        entry
      end

      def store_inertia_value(props, key, item, declaration, lazy, &read)
        props[key] = if declaration
          declaration.build(item, &read)
        elsif lazy
          read
        else
          read.call
        end
      end

      def inertia_reader(item, key, attribute, condition = nil)
        resource = self # Inertia calls the reader with the controller as self.
        on_error = @_on_error
        on_nil = condition && nil_handler
        lambda do
          value = resource.__send__(:fetch_attribute, item, key, attribute)
          # Alba also applies on_nil to the outer conditional if its body still yields nil.
          value = resource.instance_exec(item, key, condition, &on_nil) if on_nil && value.nil?
        rescue Alba::Error, FrozenError, TypeError
          raise
        rescue
          raise unless on_error == :nullify
          nil
        else
          if value.equal?(Alba::REMOVE_KEY)
            raise ArgumentError, "A lazy Alba prop returned REMOVE_KEY. Use if: to omit the key before resolving it."
          end
          value
        end
      end
    end
  end
end
