# frozen_string_literal: true

# bundle exec ruby benchmark/props.rb /path/to/baseline/checkout
# Both checkouts run in fresh processes using the invoking checkout's bundle.
require "json"
require "open3"
require "rbconfig"

def measure(iterations)
  (iterations / 5).times { yield }
  GC.start
  objects = GC.stat(:total_allocated_objects)
  start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  iterations.times { yield }
  elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
  [(elapsed * 1_000_000) / iterations, (GC.stat(:total_allocated_objects) - objects).fdiv(iterations)]
end

def run_workloads(root)
  require "active_support/all"
  require "alba"
  require "rails"
  require "inertia_rails"
  require File.join(root, "lib/alba/inertia")
  source = Alba::Inertia::Resource.instance_method(:to_inertia).source_location.first
  abort "Loaded unexpected checkout: #{source}" unless File.realpath(source).start_with?(root + "/")
  InertiaRails.configuration.live_streams_secret = "benchmark-secret"

  resource = Class.new do
    include Alba::Resource

    helper Alba::Inertia::Resource
  end
  plain = Class.new(resource) { attributes :id, :title, :count, :archived, :score }
  mixed = Class.new(plain) do
    attribute(:hint, inertia: :optional) { "hint" }
    attribute(:details, inertia: {defer: {group: "details"}}) { [] }
    attribute(:tags, inertia: {merge: {match_on: "id"}}) { [] }
  end
  conditional = Class.new(plain) do
    on_error :nullify
    attribute(:label, if: proc { |row| row.fetch(:count).positive? }) { |row| row.fetch(:title) }
  end
  scroll = Class.new(resource) do
    attribute(:items, inertia: {scroll: {scroll: :pagination, wrapper: "data"}}) { |row| {data: row.fetch(:items)} }
  end
  feed = {pagination: {page_name: "page", current_page: 1, previous_page: nil, next_page: 2}, items: [1, 2]}
  page = Class.new(resource) do
    attributes :id, :title
    attribute(:messages, inertia: {live: ->(row) { row.fetch(:channel) }}) { [] }
  end
  rows = Array.new(100) { |id| {id: id, title: "title", count: 10, archived: false, score: 2} }
  lesson = {id: 42, title: "title", channel: "lesson-42"}
  evaluator = InertiaRails::PropEvaluator.new(Object.new)
  resolve = ->(props, visit = {}) { InertiaRails::PropsResolver.new(props, evaluator: evaluator, visit: visit).resolve }
  partial = {component: true, only: ["title"]}
  one_title = {component: true, only: ["rows.0.title"]}
  definitions = Array.new(16) { |i| :"field_#{i}" }

  # Compare observable results across revisions before comparing their cost.
  results = [
    resolve.call({rows: plain.new(rows.first(2)).to_inertia}),
    resolve.call({rows: mixed.new(rows.first(2)).to_inertia}),
    resolve.call({rows: mixed.new(rows.first(2)).to_inertia}, one_title),
    resolve.call(plain.new(rows.first).to_inertia),
    resolve.call({rows: conditional.new(rows.first(2)).to_inertia}),
    resolve.call(scroll.new(feed).to_inertia),
    resolve.call(page.new(lesson).to_inertia),
    resolve.call(page.new(lesson).to_inertia, partial)
  ]

  samples = {}
  samples["Declare 16 deferred fields"] = measure(350) do
    Class.new(resource) do
      definitions.each { |name| attribute(name, inertia: {defer: {group: "details"}}) { 1 } }
    end
  end
  samples["Build 100 plain rows"] = measure(500) { plain.new(rows).to_inertia }
  samples["Resolve 100 plain rows"] = measure(150) { resolve.call({rows: plain.new(rows).to_inertia}) }
  samples["Resolve 100 conditional rows"] = measure(120) { resolve.call({rows: conditional.new(rows).to_inertia}) }
  samples["Build 100 mixed rows"] = measure(250) { mixed.new(rows).to_inertia }
  samples["Resolve 100 mixed rows"] = measure(80) { resolve.call({rows: mixed.new(rows).to_inertia}) }
  samples["Resolve one title in 100 rows"] = measure(150) { resolve.call({rows: mixed.new(rows).to_inertia}, one_title) }
  samples["Resolve single plain row"] = measure(3_000) { resolve.call(plain.new(rows.first).to_inertia) }
  samples["Resolve scroll page"] = measure(3_000) { resolve.call(scroll.new(feed).to_inertia) }
  samples["Resolve full live page"] = measure(2_000) { resolve.call(page.new(lesson).to_inertia) }
  samples["Resolve title-only live page"] = measure(5_000) { resolve.call(page.new(lesson).to_inertia, partial) }

  Alba::Inertia.config.lazy_by_default = false
  results << resolve.call({rows: plain.new(rows.first(2)).to_inertia})
  results << resolve.call({rows: mixed.new(rows.first(2)).to_inertia})
  samples["Build 100 eager plain rows"] = measure(500) { plain.new(rows).to_inertia }
  samples["Resolve 100 eager mixed rows"] = measure(80) { resolve.call({rows: mixed.new(rows).to_inertia}) }

  {results: results, samples: samples}
end

def median(values)
  sorted = values.sort
  (sorted[(sorted.length - 1) / 2] + sorted[sorted.length / 2]) / 2.0
end

if ARGV.first == "--worker"
  puts run_workloads(File.realpath(ARGV.fetch(1))).to_json
  exit
end

abort "Usage: bundle exec ruby benchmark/props.rb BASELINE_CHECKOUT" unless ARGV.length == 1
roots = [File.realpath(ARGV.first), File.expand_path("..", __dir__)]
rounds = Integer(ENV.fetch("ROUNDS", 6))
abort "ROUNDS must be positive" unless rounds.positive?
abort "Choose two different checkouts" if roots.uniq.length != 2
samples = roots.to_h { |root| [root, []] }
expected = nil

rounds.times do |i|
  (i.even? ? roots : roots.reverse).each do |root|
    out, err, status = Open3.capture3(RbConfig.ruby, __FILE__, "--worker", root)
    abort err unless status.success?
    data = JSON.parse(out)
    expected ||= data.fetch("results")
    abort "Resolved outputs differ in #{root}" unless expected == data.fetch("results")
    samples.fetch(root) << data.fetch("samples")
  end
end

puts "#{RUBY_DESCRIPTION}, Alba #{Gem.loaded_specs.fetch("alba").version}, Inertia Rails #{Gem.loaded_specs.fetch("inertia_rails").version}"
puts "#{rounds} alternating runs, medians per operation. Times in microseconds."
puts "Workload                          Base µs   Spike µs    Change   Base alloc  Spike alloc"
samples.fetch(roots.first).first.each_key do |workload|
  base, spike = roots.map { |root| samples.fetch(root).map { |sample| sample.fetch(workload) }.transpose.map { |xs| median(xs) } }
  puts format("%-30s %10.1f %10.1f %+8.1f%% %12.1f %12.1f", workload, base.first, spike.first, 100 * (spike.first / base.first - 1), base.last, spike.last)
end
