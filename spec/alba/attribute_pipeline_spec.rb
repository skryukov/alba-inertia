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

  it "applies on_error to the predicate and preserves its optional wrapper" do
    page.on_error :nullify
    page.attribute(:broken, if: proc { raise "predicate failed" }, inertia: :optional) { raise "unexpected read" }
    resource = page.new(Object.new)
    expect(resolve_props(resource.to_inertia).first).to be_empty
    expect(resolve_props(resource.to_inertia, component: true, only: ["broken"]).first).to eq(broken: nil)
  end

  it "bypasses the cache when a condition fails under nullify" do
    allow(InertiaRails).to receive(:cache_store).and_return(ActiveSupport::Cache::MemoryStore.new)
    page.on_error :nullify
    visible = proc { |row| row.fetch(:visible) }
    page.attribute(:title, if: visible, inertia: {cache: "title"}) { "previous" }
    page.attribute(:notes, if: visible, inertia: {optional: {cache: "notes"}}) { "previous" }
    visit = {component: true, only: %w[title notes]}
    resolve_props(page.new({visible: true}).to_inertia, **visit)

    expect(resolve_props(page.new({}).to_inertia).first).to eq(title: nil)
    expect(resolve_props(page.new({}).to_inertia, **visit).first).to eq(title: nil, notes: nil)
  end

  it "does not reuse a previous once prop when a condition is nullified" do
    page.on_error :nullify
    failed = proc { raise "failed" }
    page.attribute(:title, if: failed, inertia: :once) { "unused" }
    page.attribute(:notes, if: failed, inertia: {defer: {once: true, group: "extra"}}) { [] }

    props, metadata = resolve_props(page.new({}).to_inertia, except_once: %w[title notes])
    expect(props).to eq(title: nil)
    expect(metadata).to eq(deferredProps: {"extra" => ["notes"]})
  end

  it "skips stream lookup for a nullified condition", skip: !InertiaRails.respond_to?(:live) do
    page.on_error :nullify
    page.attribute(:data, if: proc { raise "failed" }, inertia: {live: ->(_) { raise "unexpected lookup" }}) { 1 }
    expect(resolve_props(page.new({}).to_inertia)).to eq([{data: nil}, {}])
  end

  it "reports a value-dependent select before reading lazy props" do
    page.define_method(:select) { |_key, value| !value.nil? }
    page.attribute(:slow, inertia: :optional) { raise "unexpected read" }
    expect { page.new(Object.new).to_inertia }.to raise_error(ArgumentError, /select/)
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
    expect { resolve_props(resource.to_inertia) }.to raise_error(ArgumentError, /REMOVE_KEY/)

    allow(Alba::Inertia.config).to receive(:lazy_by_default).and_return(false)
    expect(resource.to_inertia).to eq(resource.serializable_hash).and be_empty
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
    props = page.new({user: {id: 42}}).to_inertia
    expect(resolve_props(props).first).to be_empty
    expect(props.fetch("account")).to be_a(InertiaRails::DeferProp)
  end

  it "keeps the transformed key for a lazy nullified predicate and value" do
    Alba.inflector = :active_support
    page.transform_keys :lower_camel
    page.on_error :nullify
    page.attribute(:first_name, if: proc { raise "oops" }, inertia: :optional) { "never" }
    page.attribute(:last_name, inertia: :optional) { raise "oops" }
    [true, false].each do |lazy|
      allow(Alba::Inertia.config).to receive(:lazy_by_default).and_return(lazy)
      props = page.new(nil).to_inertia
      expect(resolve_props(props, component: true, only: ["firstName", "lastName"]).first).to eq(firstName: nil, lastName: nil)
    end
  ensure
    Alba.inflector = nil
  end

  [true, false].each do |lazy|
    context "with lazy_by_default = #{lazy}" do
      before { allow(Alba::Inertia.config).to receive(:lazy_by_default).and_return(lazy) }

      it "never runs skipped optional, cached or deferred readers" do
        calls = []
        page.attribute(:title) { "Title" }
        page.attribute(:optional, if: proc { true }, inertia: :optional) { calls << :optional }
        page.attribute(:deferred, inertia: :defer) { calls << :deferred }
        page.attribute(:cached, inertia: {cache: "items"}) { calls << :cached }
        expect(resolve_props(page.new({}).to_inertia, component: true, only: ["title"])).to eq([{title: "Title"}, {}])
        expect(calls).to be_empty
      end

      it "rejects a value-dependent condition without reading the wrapped field" do
        reads = 0
        page.on_error :nullify
        page.attribute(:stats, inertia: :defer, if: proc { |_, n| n > 0 }) { reads += 1 }
        expect { page.new(nil).to_inertia }.to raise_error(ArgumentError, /record-only/)
        expect(reads).to eq(0)
      end

      it "rejects a second argument even when the predicate ignores it" do
        page.attribute(:stats, if: proc { |post, _value| post.present? }) { raise "unexpected read" }
        expect { page.new({id: 1}).to_inertia }.to raise_error(ArgumentError, /record-only.*stats/)
      end

      [:select, :ignore, :handler].each do |policy|
        it "rejects #{policy} before reading wrapped values" do
          reads = []
          case policy
          when :select then page.define_method(:select) { |_, value| !value.nil? }
          when :ignore then page.on_error :ignore
          when :handler then page.on_error { Alba::REMOVE_KEY }
          end
          page.attribute(:title) { reads << :title }
          page.attribute(:details, inertia: :optional) { reads << :details }
          expect { page.new(nil).to_inertia }.to raise_error(ArgumentError, /select|on_error/)
          expect(reads).to be_empty
        end
      end
    end
  end
end

RSpec.describe "Plain eager props follow the same selection rules" do
  [:select, :ignore, :handler, :value].each do |policy|
    it "rejects #{policy} on the page even with the global lazy default off" do
      allow(Alba::Inertia.config).to receive(:lazy_by_default).and_return(false)
      page = Class.new do
        include Alba::Resource

        helper Alba::Inertia::Resource
      end
      case policy
      when :select then page.define_method(:select) { |_, v| !v.nil? }
      when :ignore then page.on_error :ignore
      when :handler then page.on_error { Alba::REMOVE_KEY }
      when :value then page.attribute(:stat, if: proc { |_, n| n > 0 }) { raise "unexpected read" }
      end
      page.attributes :name
      expect { page.new({name: "Ada"}).to_inertia }.to raise_error(ArgumentError, /select|on_error|record-only/)
    end
  end
end
