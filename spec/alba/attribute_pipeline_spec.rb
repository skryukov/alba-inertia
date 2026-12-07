# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Alba field selection in Inertia props" do
  let(:page) do
    Class.new do
      include Alba::Resource

      helper Alba::Inertia::Resource
    end
  end

  it "checks conditions per row and leaves passing optional fields unread until requested" do
    reads = []
    page.attributes :id
    page.attribute(:secret, if: proc { |row| row[:visible] }, inertia: :optional) do |row|
      reads << row[:id]
      row[:id]
    end
    rows = [{id: 1, visible: false}, {id: 2, visible: true}]
    props = page.new(rows).to_inertia

    expect(props.map(&:keys)).to eq([["id"], ["id", "secret"]])
    expect(reads).to be_empty
    expect(props.last.fetch("secret").call(self)).to eq(2)
    expect(reads).to eq([2])
  end

  it "omits failed conditions from props and deferred metadata" do
    page.attribute(:secret, if: proc { false }, inertia: :defer) { raise "hidden" }
    page.attribute(:name) { "x" }
    resource = page.new(Object.new)
    expect(resource.to_inertia.keys).to eq(resource.serializable_hash.keys)
    props, metadata = resolve_props(resource.to_inertia)
    expect(props).to eq(name: "x")
    expect(metadata).not_to have_key(:deferredProps)
  end

  it "nullifies a failed lazy read only when the visit selects it" do
    reads = []
    page.on_error :nullify
    page.attribute(:name) { "x" }
    page.attribute(:broken) do
      reads << :broken
      raise "boom"
    end
    resource = page.new(Object.new)
    props, = resolve_props(resource.to_inertia, component: true, only: ["name"])
    expect(props).to eq(name: "x")
    expect(reads).to be_empty
    expect(resolve_props(resource.to_inertia).first).to eq(name: "x", broken: nil)
    expect(reads).to eq([:broken])
  end

  it "keeps Alba's unhandled error classes" do
    page.on_error :nullify
    page.attribute(:broken) { raise TypeError, "bad type" }
    expect { resolve_props(page.new(Object.new).to_inertia) }.to raise_error(TypeError, "bad type")
  end

  it "passes Alba's output key to on_nil" do
    page.on_nil { |_record, key| key.class.name }
    page.attribute(:value) { nil }
    resource = page.new(Object.new)
    expect(resource.to_inertia.transform_values(&:call)).to eq(resource.serializable_hash)
  end

  it "applies eager select to values before building their wrappers" do
    allow(Alba::Inertia.config).to receive(:lazy_by_default).and_return(false)
    page.define_method(:select) { |_key, value| !value.nil? }
    page.attribute(:keep, inertia: :always) { false }
    page.attribute(:drop, inertia: :defer) { nil }
    page.attribute(:name) { "x" }
    resource = page.new(Object.new)
    props = resource.to_inertia
    expect(props.keys).to eq(resource.serializable_hash.keys)
    expect(props.fetch("keep")).to be_a(InertiaRails::AlwaysProp)
    expect(resolve_props(props)).to eq([{keep: false, name: "x"}, {}])
  end

  it "passes the original attribute to a three-argument select on Alba versions that support it" do
    skip "Alba only supports two-argument select" unless page.respond_to?(:_select_arity)
    allow(Alba::Inertia.config).to receive(:lazy_by_default).and_return(false)
    page.define_method(:select) { |_key, _value, attribute| attribute.is_a?(Proc) }
    page.attributes :name
    page.attribute(:label) { "x" }
    resource = page.new(Struct.new(:name).new("Ada"))
    expect(resource.to_inertia).to eq("label" => "x").and eq(resource.serializable_hash)
  end

  it "applies on_error to the predicate and preserves its optional wrapper" do
    page.on_error :nullify
    page.attribute(:broken, if: proc { raise "predicate failed" }, inertia: :optional) { raise "unexpected read" }
    resource = page.new(Object.new)
    expect(resolve_props(resource.to_inertia).first).to be_empty
    expect(resolve_props(resource.to_inertia, component: true, only: ["broken"]).first).to eq(broken: nil)
  end

  it "keeps the keys chosen by an eager error handler" do
    allow(Alba::Inertia.config).to receive(:lazy_by_default).and_return(false)
    page.on_error { |_error, _row, key| (key == :broken) ? [:fallback, false] : Alba::REMOVE_KEY }
    page.attribute(:broken) { raise "rename" }
    page.attribute(:hidden) { raise "omit" }
    resource = page.new(Object.new)
    expect(resource.to_inertia).to eq(fallback: false)
  end

  it "reports a value-dependent select before reading lazy props" do
    page.define_method(:select) { |_key, value| !value.nil? }
    page.attribute(:slow, inertia: :optional) { raise "unexpected read" }
    expect { page.new(Object.new).to_inertia }.to raise_error(ArgumentError, /select.*lazy_by_default/)
  end

  it "supports on_error :ignore in eager mode and reports it in lazy mode" do
    page.on_error :ignore
    page.attribute(:bad) { raise "omit me" }
    page.attribute(:ok) { nil }
    resource = page.new(Object.new)
    expect { resource.to_inertia }.to raise_error(ArgumentError, /on_error.*lazy_by_default/)

    allow(Alba::Inertia.config).to receive(:lazy_by_default).and_return(false)
    expect(resource.to_inertia).to eq(resource.serializable_hash)
  end

  it "lets Alba evaluate value-dependent conditions in its own order" do
    reads = 0
    page.attribute(:value, if: proc { |_row, second| second.even? }) { reads += 1 }
    page.attribute(:hidden, if: proc { |_row, value| value }, inertia: :defer) { false }
    resource = page.new(Object.new)
    expected = resource.serializable_hash
    alba_reads = reads
    reads = 0
    expect(resource.to_inertia.transform_values(&:call)).to eq(expected)
    expect(reads).to eq(alba_reads)
  end

  it "preserves on_nil for a passing condition even when the body handler returns nil" do
    page.on_nil { |_row, _key, attribute| "fallback" if attribute.is_a?(Alba::ConditionalAttribute) }
    page.attribute(:value, if: proc { true }) { nil }
    resource = page.new(Object.new)
    expect(resource.to_inertia.transform_values(&:call)).to eq(resource.serializable_hash)
  end

  it "omits associations excluded by within, including conditional associations" do
    child = Class.new { include Alba::Resource }
    child.attributes :id
    page.has_one :child, resource: child, inertia: :optional
    page.has_one :other, resource: child, if: proc { true }
    resource = page.new(Object.new, within: [])
    expect(resource.to_inertia).to eq(resource.serializable_hash).and be_empty
  end

  it "omits an explicit REMOVE_KEY eagerly and identifies an unsupported late omission" do
    page.on_nil { Alba::REMOVE_KEY }
    page.attribute(:value, if: proc { true }) { nil }
    resource = page.new(Object.new)
    expect { resolve_props(resource.to_inertia) }.to raise_error(ArgumentError, /REMOVE_KEY.*if:/)

    allow(Alba::Inertia.config).to receive(:lazy_by_default).and_return(false)
    expect(resource.to_inertia).to eq(resource.serializable_hash).and be_empty
  end
end
