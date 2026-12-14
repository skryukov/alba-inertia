# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Alba field selection in Inertia props" do
  def resolve_props(props, **visit)
    InertiaRails::PropsResolver.new(props, evaluator: InertiaRails::PropEvaluator.new(self), visit: visit).resolve
  end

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
    page.attribute(:hidden, if: proc { false }) { "hidden" }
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
    page.on_error { |_error, _row, key| (key == :broken) ? [:fallback, false] : Alba::REMOVE_KEY }
    page.attribute(:broken) { raise "rename" }
    page.attribute(:hidden) { raise "omit" }
    resource = page.new(Object.new)
    expect { resource.to_inertia }.to raise_error(ArgumentError, /on_error.*lazy_by_default/)

    allow(Alba::Inertia.config).to receive(:lazy_by_default).and_return(false)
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

  it "applies eager error handlers to plain and wrapped fields in the same row" do
    allow(Alba::Inertia.config).to receive(:lazy_by_default).and_return(false)
    page.on_error { |_error, _row, key| [:"fallback_#{key}", false] }
    page.attribute(:plain) { raise "plain" }
    page.attribute(:wrapped, inertia: :always) { raise "wrapped" }
    props = page.new(Object.new).to_inertia
    expect(props.fetch(:fallback_plain)).to be(false)
    expect(props.fetch(:fallback_wrapped)).to be_a(InertiaRails::AlwaysProp)
    expect(resolve_props(props).first).to eq(fallback_plain: false, fallback_wrapped: false)
  end

  it "does not let on_error swallow invalid Inertia declarations" do
    page.on_error :nullify
    page.attribute(:invalid, if: proc { true }, inertia: {cache: {}}) { "unused" }
    expect { page.new(nil).to_inertia }.to raise_error(ArgumentError, /key/)
  end

  it "checks symbol conditions once per item in a keyed collection" do
    checks = 0
    page.collection_key :slug
    page.define_method(:visible?) do
      checks += 1
      true
    end
    page.attribute(:title, if: :visible?) { |item| item.slug.upcase }
    row = Struct.new(:slug)
    props = page.new([row.new("a"), row.new("b")]).to_inertia
    expect(checks).to eq(2)
    expect(props.fetch("b").fetch("title").call).to eq("B")
    expect(checks).to eq(2)
  end

  it "isolates value-dependent selection from unrelated fields on a partial reload" do
    reads = []
    page.attributes :title
    page.attribute(:rating, if: proc { |_row, rating| rating.positive? }) do
      reads << :rating
      3
    end
    page.attribute(:unrelated) { reads << :unrelated }
    page.attribute(:optional, inertia: :optional) { reads << :optional }
    resource = page.new({title: "Hi"})
    props = resource.to_inertia
    expect(reads).not_to be_empty
    expect(reads.uniq).to eq([:rating])
    expect(resolve_props(props, component: true, only: ["title"]).first).to eq(title: "Hi")
    expect(reads.uniq).to eq([:rating])
  end

  it "uses a cached value after the predicate and omits rejected deferred metadata" do
    reads = 0
    page.attribute(:visible, inertia: :optional, if: proc { |_row, n| n > 0 }) { reads += 1 }
    page.attribute(:hidden, inertia: :defer, if: proc { |_row, n| n > 0 }) { 0 }
    page.attributes :title
    props = page.new({title: "A"}).to_inertia
    count = reads
    expect(resolve_props(props)).to eq([{title: "A"}, {}])
    expect(resolve_props(props, component: true, only: ["visible"]).first).to eq(visible: 1)
    expect(reads).to eq(count)
  end

  it "allows select per call and shows the cost of opting into eager selection" do
    reads = []
    page.define_method(:select) { |_key, v| !v.nil? }
    page.attributes :title
    page.attribute(:details, inertia: :optional) {
      reads << :details
      42
    }
    page.attribute(:hidden, inertia: :defer) { nil }
    resource = page.new({title: "T"})
    expect { resource.to_inertia }.to raise_error(ArgumentError, /select/)
    expect(reads).to be_empty
    props = resource.to_inertia(eager: true)
    expect(resolve_props(props, component: true, only: ["title"])).to eq([{title: "T"}, {}])
    expect(reads).to eq([:details])
    expect(resolve_props(props, component: true, only: ["details"]).first).to eq(details: 42)
    expect(reads).to eq([:details])
    expect { resource.to_inertia }.to raise_error(ArgumentError, /select/)
  end

  it "leaves optional fields unread when only plain fields default to eager" do
    page.attributes :title
    allow(Alba::Inertia.config).to receive(:lazy_by_default).and_return(false)
    page.attribute(:details, inertia: :optional) { raise "not requested" }
    props = page.new({title: "T"}).to_inertia
    expect(props.fetch("title")).to eq("T")
    expect(resolve_props(props)).to eq([{title: "T"}, {}])
  end

  it "respects nested entity policies without requiring eager mode on the page" do
    child = Class.new do
      include Alba::Resource

      attributes :active, :absent
      on_error :ignore

      def select(_key, value)
        !value.nil?
      end
    end
    page.one :member, resource: child
    props = page.new({member: {active: false}}).to_inertia
    expect(resolve_props(props).first.as_json).to eq("member" => {"active" => false})
  end

  it "preserves wrapped field names chosen by the error handler and drops rejected ones" do
    page.on_error { |_error, _row, key| (key == :bad) ? [:replacement, 42] : Alba::REMOVE_KEY }
    page.attribute(:bad, inertia: :optional) { raise "renamed" }
    page.attribute(:missing, inertia: :defer) { raise "gone" }
    page.attribute(:title) { "A" }
    props = page.new(nil).to_inertia(eager: true)
    expect(resolve_props(props)).to eq([{title: "A"}, {}])
    expect(resolve_props(props, component: true, only: ["replacement"]).first).to eq(replacement: 42)
  end

  it "lets Alba omit even a wrapped nil before Inertia records metadata" do
    page.on_nil { Alba::REMOVE_KEY }
    page.attribute(:hidden, inertia: :defer) { nil }
    page.attribute(:empty, inertia: :optional) { nil }
    page.attribute(:title, inertia: {optional: false}) { "A" }
    resource = page.new(Object.new)
    expect { resolve_props(resource.to_inertia, component: true, only: ["empty"]) }.to raise_error(ArgumentError, /REMOVE_KEY/)
    props = resource.to_inertia(eager: true)
    expect(props).to eq("title" => "A")
    expect(resolve_props(props)).to eq([{title: "A"}, {}])
  end

  it "can opt a resource into eager selection for zero-argument controller calls" do
    page.class_eval do
      attributes :title, :blank

      def select(_key, value)
        !value.nil?
      end

      def to_inertia
        super(eager: true)
      end
    end
    expect(page.new({title: "A", blank: nil}).to_inertia).to eq("title" => "A")
    expect(Alba::Inertia.config.lazy_by_default).to be(true)
  end

  it "keeps a conditional string-named attribute optional even when the condition passes" do
    page.attribute("notes", if: proc { true }, inertia: :optional) { "private" }
    props = page.new(nil).to_inertia
    expect(resolve_props(props).first).to eq({})
    expect(resolve_props(props, component: true, only: ["notes"]).first).to eq(notes: "private")
  end

  it "keeps a deferred association with a string alias out of the initial response" do
    child = Class.new { include Alba::Resource }
    child.attributes :id
    page.one :user, resource: child, key: "account", if: proc { true }, inertia: :defer
    props = page.new({user: {id: 42}}).to_inertia(eager: true)
    expect(resolve_props(props).first).to be_empty
    expect(props.fetch("account")).to be_a(InertiaRails::DeferProp)
  end

  it "keeps the original wrapper if a selected value is false" do
    page.define_method(:select) { |_key, v| !v.nil? }
    page.attribute(:one, inertia: :optional) { false }
    page.attribute(:two, inertia: :optional) { 2 }
    props = page.new(nil).to_inertia(eager: true)
    expect(resolve_props(props, component: true, only: ["one", "two"]).first).to eq(one: false, two: 2)
  end

  it "keeps the transformed key for a lazy nullified predicate and value" do
    Alba.inflector = :active_support
    page.transform_keys :lower_camel
    page.on_error :nullify
    page.attribute(:first_name, if: proc { raise "oops" }, inertia: :optional) { "never" }
    page.attribute(:last_name, inertia: :optional) { raise "oops" }
    [true, false].each do |eager|
      props = page.new(nil).to_inertia(eager: eager)
      expect(resolve_props(props, component: true, only: ["firstName", "lastName"]).first).to eq(firstName: nil, lastName: nil)
    end
  ensure
    Alba.inflector = nil
  end
end
