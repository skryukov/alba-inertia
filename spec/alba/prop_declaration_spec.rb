# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Inertia prop declarations" do
  let(:page) do
    Class.new do
      include Alba::Resource

      helper Alba::Inertia::Resource
    end
  end

  let(:pagination) { {page_name: "page", current_page: 1, previous_page: nil, next_page: 2} }

  it "matches the adapter's named scroll wrapper with either declaration syntax", skip: !defined?(InertiaRails::PropEvaluator) do
    native = InertiaRails.scroll(metadata: pagination, wrapper: "data") { {data: [1]} }
    expected = resolve_props({items: native})
    declarations = [{scroll: :pagination, wrapper: "data"}, {scroll: {scroll: :pagination, wrapper: "data"}}]

    declarations.each do |options|
      page.attribute(:items, inertia: options) { {data: [1]} }
      expect(resolve_props(page.new({pagination: pagination}).to_inertia)).to eq(expected)
    end
  end

  it "preserves errors raised by a pagination accessor" do
    record = Object.new
    def record.scroll_meta = raise("page calculation failed")
    page.attribute(:items, inertia: :scroll) { [] }

    expect { page.new(record).to_inertia }.to raise_error(RuntimeError, "page calculation failed")
  end

  it "marks flat and nested deferred props optional for Typelizer", skip: !defined?(InertiaRails::PropEvaluator) do
    expect(page).to receive(:typelize).with(flat: [optional: true])
    expect(page).to receive(:typelize).with(nested: [optional: true])
    expect(page).to receive(:typelize).with(extra: [optional: true])
    page.attribute(:flat, inertia: {scroll: :pagination, defer: true}) { [] }
    page.attribute(:nested, inertia: {scroll: {scroll: :pagination, defer: true}}) { [] }
    page.attribute(:extra, inertia: {defer: {}}) { [] }

    props, metadata = resolve_props(page.new({pagination: pagination}).to_inertia)
    expect(props).to be_empty
    expect(metadata.fetch(:deferredProps).values.flatten).to contain_exactly("flat", "nested", "extra")
  end

  it "evaluates the once freshness callback for the selected record", skip: !defined?(InertiaRails::PropEvaluator) do
    calls = []
    fresh = ->(record) do
      calls << :fresh
      record.fetch(:fresh)
    end
    page.attribute(:plans, inertia: {once: {key: "plans", fresh: fresh}}) do
      calls << :value
      ["Pro"]
    end
    page.attribute(:title) { "Plans" }

    props, = resolve_props(page.new({}).to_inertia, component: true, only: ["title"])
    expect(props).to eq(title: "Plans")
    expect(calls).to be_empty

    props, = resolve_props(page.new({fresh: false}).to_inertia, except_once: ["plans"])
    expect(props).to eq(title: "Plans")
    expect(calls).to eq([:fresh])

    props, = resolve_props(page.new({fresh: true}).to_inertia, except_once: ["plans"])
    expect(props.fetch(:plans)).to eq(["Pro"])
    expect(calls).to include(:value)
  end

  it "skips both stream lookup and field evaluation on unrelated partial visits", skip: !InertiaRails.respond_to?(:live) do
    page.attribute(:incoming, inertia: {live: ->(record) { record.fetch(:lesson) }}) { raise "field was read" }
    page.attribute(:title) { "Lesson" }

    props, metadata = resolve_props(page.new({}).to_inertia, component: true, only: ["title"])
    expect(props).to eq(title: "Lesson")
    expect(metadata).not_to have_key(:liveProps)
  end

  it "rejects a live source inside another prop's options" do
    [{defer: {live: :lesson}}, {cache: {key: "items", live: :lesson}}, {optional: {cache: {live: :lesson}}}].each do |options|
      expect { page.inertia_prop(:items, **options) }.to raise_error(ArgumentError, /live: cannot be combined/)
    end
  end

  it "takes ownership of its options and lets a subclass replace an inherited declaration", skip: !defined?(InertiaRails::CachedProp) do
    settings = {cache: {key: "labels"}}
    page.attribute("labels", inertia: {optional: settings}) { [] }
    child = Class.new(page)
    child.inertia_prop :labels, always: true
    settings[:cache].clear

    2.times { expect(page.new({}).to_inertia.fetch("labels")).to be_cached }
    expect(child.new({}).to_inertia.fetch("labels")).to be_a(InertiaRails::AlwaysProp)
    expect(page.inertia_metadata.fetch(:labels)).to eq(optional: {cache: {key: "labels"}})
  end

  it "keeps a nil stream eager when ordinary props are eager", skip: !InertiaRails.respond_to?(:live) do
    allow(Alba::Inertia.config).to receive(:lazy_by_default).and_return(false)
    page.attribute(:incoming, inertia: {live: :lesson}) { false }

    expect(page.new({lesson: nil}).to_inertia).to eq("incoming" => false)
  end
end
