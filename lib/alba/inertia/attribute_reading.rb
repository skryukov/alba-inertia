# frozen_string_literal: true

module Alba
  module Inertia
    # Alba chooses keys while it reads values. Inertia can read a field later,
    # after the response keys are fixed.
    module AttributeReading
      private

      def inertia_key_policy
        custom_select = defined?(@_select_arity) ? @_select_arity : method(:select).owner != Alba::Resource::InstanceMethods
        return :select if custom_select
        :on_error if @_on_error == :ignore || @_on_error.is_a?(Proc)
      end

      def inertia_condition_needs_value?(condition)
        # Alba passes the attribute value as the predicate's second argument.
        predicate = condition.instance_variable_get(:@condition)
        predicate.is_a?(Proc) && predicate.arity >= 2
      end

      def excluded_inertia_association?(attribute)
        attribute.is_a?(Alba::Association) && !check_within(attribute.name.to_sym)
      end

      def evaluated_inertia_values(record, name, attribute)
        entry = {}
        set_key_and_attribute_body_from(record, name, attribute, entry)
        entry
      rescue => error
        recovered_inertia_values(error, record, name, attribute)
      end

      def recovered_inertia_values(error, record, name, attribute)
        case error
        when Alba::Error, FrozenError, TypeError then raise error
        end
        entry = {}
        handle_error(error, record, name, attribute, entry)
        entry.delete(Alba::REMOVE_KEY)
        entry
      end

      def inertia_reader(record, key, attribute, condition = nil)
        resource = self # Inertia calls the reader with the controller as self.
        on_error = @_on_error
        on_nil = condition && nil_handler
        lambda do
          value = resource.__send__(:fetch_attribute, record, key, attribute)
          value = resource.instance_exec(record, key, condition, &on_nil) if on_nil && value.nil?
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
