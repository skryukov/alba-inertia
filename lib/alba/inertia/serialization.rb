# frozen_string_literal: true

module Alba
  module Inertia
    # Keep Alba's private field selection and value lookup here. Inertia needs
    # the final prop keys before it can decide which values to request.
    module Serialization
      def to_inertia(eager: false)
        mode = inertia_read_mode(eager)
        return inertia_attributes(object, mode) unless Alba.collection?(object)

        # Transform keys once per collection. Conditions still run per row.
        fields = @_attributes.map { |name, attribute| [name, attribute, transform_key(name)] }
        return object.map { |item| inertia_attributes(item, mode, fields) }.to_a unless @_collection_key

        object.to_h do |item|
          [Alba.regularize_key(item.public_send(@_collection_key)), inertia_attributes(item, mode, fields)]
        end
      end

      private

      def inertia_attributes(item, mode, fields = @_attributes)
        metadata = self.class.inertia_metadata
        lazy = mode == :lazy
        props = {}

        fields.each do |name, attribute, key|
          options = metadata[name]
          if !lazy && !options
            write_inertia_attribute(item, name, attribute, props)
            next
          end

          conditional = attribute.is_a?(Alba::ConditionalAttribute)
          if mode == :eager || (conditional && inertia_needs_value?(attribute))
            # The predicate may need the value, or an error handler may rename the key.
            entry = {}
            write_inertia_attribute(item, name, attribute, entry)
            next if entry.empty?
            key, value = entry.first
            read = -> { value }
          else
            key ||= transform_key(name)
            read = inertia_reader(item, key, attribute, conditional)
            next unless read
          end

          props[key] = options ? PropBuilder.build(read, options, item, lazy: lazy) : read
        end
        props
      end

      # With lazy_by_default off, explicit wrappers can still defer reads.
      def inertia_read_mode(eager)
        return :eager if eager

        custom_select = defined?(@_select_arity) ? @_select_arity : method(:select).owner != Alba::Resource::InstanceMethods
        policy = :select if custom_select
        policy ||= :on_error if @_on_error == :ignore || @_on_error.is_a?(Proc)
        return policy ? :eager : :lazy_wrappers unless Alba::Inertia.config.lazy_by_default
        raise ArgumentError, "Alba #{policy} requires to_inertia(eager: true) or lazy_by_default = false." if policy
        :lazy
      end

      def write_inertia_attribute(item, name, attribute, props)
        set_key_and_attribute_body_from(item, name, attribute, props)
      rescue Alba::Error, FrozenError, TypeError
        raise
      rescue => error
        # A nullified prop still needs to match the key requested by Inertia.
        if @_on_error == :nullify
          props[transform_key(name)] = nil
        else
          handle_error(error, item, name, attribute, props)
          props.delete(Alba::REMOVE_KEY) # Older Alba versions write the marker as a key.
        end
      end

      # Let Alba decide whether it needs to read a value to check its condition.
      # The private predicate gained a question mark in Alba 3.7.4.
      def inertia_needs_value?(attribute)
        if attribute.respond_to?(:with_two_arity_proc_condition?, true)
          attribute.__send__(:with_two_arity_proc_condition?)
        else
          attribute.__send__(:with_two_arity_proc_condition)
        end
      end

      def inertia_reader(item, key, attribute, conditional)
        if conditional
          condition = attribute
          attribute = condition.with_passing_condition(resource: self, object: item) { |body| body }
          return if attribute.equal?(Alba::REMOVE_KEY)
        end
        return if attribute.is_a?(Alba::Association) && !check_within(attribute.name.to_sym)

        resource = self # Inertia evaluates the lambda with the controller as self.
        -> { resource.__send__(:inertia_value, item, key, attribute, condition) }
      rescue Alba::Error, FrozenError, TypeError
        raise
      rescue
        raise unless @_on_error == :nullify
        -> {}
      end

      def inertia_value(item, key, attribute, condition)
        value = fetch_attribute(item, key, attribute)
        # Alba applies on_nil to both the body and its enclosing condition.
        value = instance_exec(item, key, condition, &nil_handler) if condition && value.nil? && nil_handler
      rescue Alba::Error, FrozenError, TypeError
        raise
      rescue
        raise unless @_on_error == :nullify
        nil
      else
        if value.equal?(Alba::REMOVE_KEY)
          raise ArgumentError, "A lazy prop returned REMOVE_KEY. Use if: or to_inertia(eager: true) to omit it before resolution."
        end
        value
      end
    end
  end
end
