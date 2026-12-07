# frozen_string_literal: true

module Alba
  module Inertia
    module CacheOptions
      def self.call(kind, options)
        settings = options.fetch(kind)
        settings = {key: settings} unless settings.is_a?(Hash)
        validate!(settings)
        key = settings.fetch(:key)
        keywords = settings.except(:key)
        PropDeclaration.new(options) { |_record, read| ::InertiaRails.cache(key, **keywords, &read) }
      end

      def self.validate!(settings)
        prop_types = settings.keys & PropDeclaration::TYPES
        raise ArgumentError, "Unsupported prop types inside cache: #{prop_types.inspect}" if prop_types.any?
        raise ArgumentError, "cache: hash requires a :key" unless settings.key?(:key)
      end
    end
  end
end
