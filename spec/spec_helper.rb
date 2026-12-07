# frozen_string_literal: true

require "active_support/all"
require "alba"
require "rails"
require "inertia_rails"
require "alba/inertia"

module InertiaPageExamples
  def resolve_props(props, **visit)
    InertiaRails::PropsResolver.new(props, evaluator: InertiaRails::PropEvaluator.new(self), visit: visit).resolve
  end
end

RSpec.configure do |config|
  config.include InertiaPageExamples

  # Enable flags like --only-failures and --next-failure
  config.example_status_persistence_file_path = ".rspec_status"

  # Disable RSpec exposing methods globally on `Module` and `main`
  config.disable_monkey_patching!

  config.expect_with :rspec do |c|
    c.syntax = :expect
  end
end
