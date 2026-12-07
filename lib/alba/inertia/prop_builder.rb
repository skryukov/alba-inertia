# frozen_string_literal: true

require_relative "prop_declaration"

module Alba
  module Inertia
    class PropBuilder
      ONCE_KEYS = PropDeclaration::ONCE_KEYS

      def self.build(evaluation_block, options, object = nil)
        PropDeclaration.compile(options).build(object, &evaluation_block)
      end
    end
  end
end
