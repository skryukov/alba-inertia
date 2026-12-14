# frozen_string_literal: true

require "spec_helper"

RSpec.describe Alba::Inertia::Resource do
  let(:test_resource_class) do
    Class.new do
      include Alba::Resource
      include Alba::Inertia::Resource

      def self.name
        "TestResource"
      end
    end
  end

  let(:valid_page_meta) { {page_name: "page", current_page: 5, previous_page: 4, next_page: nil} }

  describe ".inertia_prop" do
    it "marks existing attribute for wrapping" do
      test_resource_class.attributes :name
      test_resource_class.inertia_prop :name, optional: true

      resource = test_resource_class.new({name: "Test"})

      # as_json returns normal value
      expect(resource.as_json["name"]).to eq("Test")

      # to_inertia wraps it
      expect(resource.to_inertia["name"]).to be_a(InertiaRails::OptionalProp)
    end

    it "stores metadata with hash options" do
      test_resource_class.inertia_prop :data, defer: {merge: true}

      expect(test_resource_class.inertia_metadata[:data]).to eq(defer: {merge: true})
    end
  end

  describe "#to_inertia" do
    it "reports the required adapter version before looking up a live stream" do
      allow(InertiaRails).to receive(:respond_to?).and_call_original
      allow(InertiaRails).to receive(:respond_to?).with(:live).and_return(false)
      stream = ->(_) { raise "unexpected lookup" }
      expect { test_resource_class.attribute(:incoming, inertia: {live: stream}) { 1 } }
        .to raise_error(ArgumentError, /inertia_rails 3.24/)
    end

    describe "live props", skip: !InertiaRails.respond_to?(:live) && "Live props require inertia_rails 3.24+" do
      before do
        allow(InertiaRails.configuration).to receive(:live_streams_secret).and_return("test-stream-secret")
      end

      def resolve(resource, **visit)
        InertiaRails::PropsResolver.new(resource.to_inertia, evaluator: InertiaRails::PropEvaluator.new(self), visit: visit).resolve
      end

      it "only reads the stream and value when the partial reload selects the prop" do
        calls = []
        stream = ->(row) {
          calls << :stream
          row.fetch(:lesson)
        }
        test_resource_class.attributes :title
        test_resource_class.attribute(:messages, inertia: {live: stream}) {
          calls << :value
          []
        }
        resource = test_resource_class.new({title: "Hi", lesson: "lesson-42"})

        expect(resolve(resource, component: true, only: ["title"])).to eq([{title: "Hi"}, {}])
        expect(calls).to be_empty

        props, metadata = resolve(resource, component: true, only: ["messages"])
        expect(calls).to eq([:stream, :value])
        expect(props).to eq(messages: [])
        expect(metadata.fetch(:liveProps).fetch("messages")).to eq(InertiaRails.live("lesson-42").live_metadata)
      end

      it "returns the ordinary eager value when the stream is nil and lazy props are disabled" do
        allow(Alba::Inertia.config).to receive(:lazy_by_default).and_return(false)
        test_resource_class.attribute(:incoming, inertia: {live: :lesson}) { false }
        expect(test_resource_class.new({lesson: nil}).to_inertia).to eq("incoming" => false)
      end

      it "reports invalid sources before a partial reload can skip them" do
        expect { test_resource_class.attribute(:incoming, inertia: {live: true}) { nil } }
          .to raise_error(ArgumentError, /symbol or callable/)
      end

      it "subscribes to the stream identified by a page assign" do
        test_resource_class.attribute(:title, inertia: {live: :chat_lesson}) { "Lesson chat" }
        props, metadata = resolve(test_resource_class.new({chat_lesson: "lesson-42"}))

        expect(props).to eq(title: "Lesson chat")
        expect(metadata.fetch(:liveProps).fetch("title")).to eq(InertiaRails.live("lesson-42").live_metadata)
      end

      it "reads a symbol from a record and keeps the prop value lazy" do
        row = Struct.new(:lesson).new("lesson-42")
        test_resource_class.attribute(:title, inertia: {live: :lesson, throttle: 250}) { raise "evaluated too early" }

        prop = InertiaRails::PropEvaluator.new(self).call(test_resource_class.new(row).to_inertia.fetch("title"))
        expect(prop.live_metadata).to eq(InertiaRails.live("lesson-42", throttle: 250).live_metadata)
      end

      it "resolves a callable per record and treats its array as one composite stream" do
        stream = ->(row) { [row[:lesson], :messages] }
        test_resource_class.attribute(:incoming, inertia: {live: stream}) { nil }
        rows = [{lesson: "lesson-1"}, {lesson: "lesson-2"}]

        props = test_resource_class.new(rows).to_inertia
        _, metadata = InertiaRails::PropsResolver.new({rows: props}, evaluator: InertiaRails::PropEvaluator.new(self)).resolve
        listeners = metadata.fetch(:liveProps).values_at("rows.0.incoming", "rows.1.incoming")
        expect(listeners).to eq(rows.map { |row| InertiaRails.live(row[:lesson], :messages).live_metadata })
      end

      it "rejects a live scroll prop instead of silently ignoring either option" do
        expect { test_resource_class.inertia_prop :messages, scroll: :pagy, live: :lesson }
          .to raise_error(ArgumentError, /live: cannot be combined/)
      end

      it "keeps the ordinary prop and emits no listener when the stream resolves to nil" do
        test_resource_class.attribute(:messages, inertia: {live: :chat_lesson}) { [] }
        test_resource_class.attribute(:incoming, inertia: {live: ->(row) { row[:chat_lesson] }}) { nil }

        props, metadata = resolve(test_resource_class.new({chat_lesson: nil}))
        expect(props).to eq(messages: [], incoming: nil)
        expect(metadata).not_to have_key(:liveProps)
      end
    end

    context "with a nil object" do
      it "builds props from blocks that ignore the object" do
        test_resource_class.attribute(:title) { "Reset your password" }

        result = test_resource_class.new(nil).to_inertia

        expect(result.keys).to eq(["title"])
        expect(result["title"]).to be_a(Proc)
        expect(result["title"].call).to eq("Reset your password")
      end

      it "matches serializable_hash" do
        test_resource_class.attribute(:title) { "Reset your password" }
        test_resource_class.attribute(:min_length) { |_obj| 12 }
        test_resource_class.attribute(:object_present) { |obj| !obj.nil? }

        resource = test_resource_class.new(nil)

        expect(resource.to_inertia.transform_values(&:call)).to eq(resource.serializable_hash)
      end

      context "when lazy_by_default is false" do
        around do |example|
          Alba::Inertia.config.lazy_by_default = false
          example.run
        ensure
          Alba::Inertia.reset_configuration!
        end

        it "evaluates props eagerly" do
          test_resource_class.attribute(:title) { "Reset your password" }

          result = test_resource_class.new(nil).to_inertia

          expect(result).to eq("title" => "Reset your password")
        end
      end

      it "wraps props with inertia metadata" do
        test_resource_class.attribute(:title, inertia: :always) { "Reset your password" }

        result = test_resource_class.new(nil).to_inertia

        expect(result["title"]).to be_a(InertiaRails::AlwaysProp)
      end

      it "resolves resource methods" do
        test_resource_class.attributes :title
        test_resource_class.class_eval do
          def title(_obj) = "Reset your password"
        end

        result = test_resource_class.new(nil).to_inertia

        expect(result["title"].call).to eq("Reset your password")
      end

      it "passes params to blocks" do
        test_resource_class.attribute(:locale) { params[:locale] }

        result = test_resource_class.new(nil, params: {locale: "en"}).to_inertia

        expect(result["locale"].call).to eq("en")
      end

      it "raises like serializable_hash when an attribute reads from the object" do
        test_resource_class.attributes :name

        resource = test_resource_class.new(nil)
        result = resource.to_inertia

        expect(result).to have_key("name")
        expect { resource.serializable_hash }.to raise_error(NoMethodError, /undefined method .name./)
        expect { result["name"].call }.to raise_error(NoMethodError, /undefined method .name./)
      end

      it "returns an empty hash when the resource has no attributes" do
        expect(test_resource_class.new(nil).to_inertia).to eq({})
      end
    end

    it "builds lazy, optional and deferred props for each collection item" do
      evaluations = []
      test_resource_class.attributes :id
      test_resource_class.attribute(:hint, inertia: :optional) do |row|
        evaluations << row[:id]
        "#{params[:prefix]} #{row[:id]}"
      end
      test_resource_class.attribute(:answer, inertia: :defer) { |row| row[:answer] }
      rows = [{id: 1, answer: "A"}, {id: 2, answer: "B"}]

      props = test_resource_class.new(rows, params: {prefix: "Hint"}).to_inertia

      expect(props.map { |item| item["id"].call }).to eq([1, 2])
      expect(evaluations).to be_empty
      expect(props.last["hint"]).to be_a(InertiaRails::OptionalProp)
      expect(props.last["hint"].call(self)).to eq("Hint 2")
      expect(evaluations).to eq([2])
      expect(props.first["answer"]).to be_a(InertiaRails::DeferProp)
      expect(props.first["answer"].call(self)).to eq("A")
    end

    it "returns an array of props for a lazy enumerator" do
      test_resource_class.attributes :id
      rows = [{id: 1}, {id: 2}].lazy

      props = test_resource_class.new(rows).to_inertia

      expect(props).to be_an(Array)
      expect(props.map { |item| item.fetch("id").call }).to eq([1, 2])
    end

    it "returns an empty array for an empty collection" do
      expect(test_resource_class.new([]).to_inertia).to eq([])
    end

    it "respects Alba's collection_key" do
      test_resource_class.collection_key :slug
      test_resource_class.attributes :name
      row = Struct.new(:slug, :name).new("first", "First")

      props = test_resource_class.new([row]).to_inertia

      expect(props.fetch("first").fetch("name").call).to eq("First")
    end

    it "returns lazy procs for attributes without metadata" do
      test_resource_class.attributes :name

      resource = test_resource_class.new({name: "Test"})
      result = resource.to_inertia

      # Regular attributes are wrapped in procs for lazy evaluation
      expect(result["name"]).to be_a(Proc)
      expect(result["name"].call).to eq("Test")
    end

    it "wraps optional props" do
      test_resource_class.attributes :name
      test_resource_class.inertia_prop :name, optional: true

      resource = test_resource_class.new({name: "Test"})
      result = resource.to_inertia

      expect(result["name"]).to be_a(InertiaRails::OptionalProp)
    end

    it "wraps defer props with options" do
      test_resource_class.attributes :data
      test_resource_class.inertia_prop :data, defer: {merge: true, group: "test"}

      resource = test_resource_class.new({data: [1, 2, 3]})
      result = resource.to_inertia

      expect(result["data"]).to be_a(InertiaRails::DeferProp)
    end

    it "wraps merge props with options" do
      test_resource_class.attributes :meta
      test_resource_class.inertia_prop :meta, merge: {match_on: :id}

      resource = test_resource_class.new({meta: {id: 1}})
      result = resource.to_inertia

      expect(result["meta"]).to be_a(InertiaRails::MergeProp)
    end

    it "wraps always props" do
      test_resource_class.attributes :important
      test_resource_class.inertia_prop :important, always: true

      resource = test_resource_class.new({important: "data"})
      result = resource.to_inertia

      expect(result["important"]).to be_a(InertiaRails::AlwaysProp)
    end

    it "wraps once props", skip: !defined?(InertiaRails::OnceProp) && "OnceProp not available in this version of inertia_rails" do
      test_resource_class.attributes :plans
      test_resource_class.inertia_prop :plans, once: true

      resource = test_resource_class.new({plans: ["basic", "premium"]})
      result = resource.to_inertia

      expect(result["plans"]).to be_a(InertiaRails::OnceProp)
    end

    it "wraps once props with options", skip: !defined?(InertiaRails::OnceProp) && "OnceProp not available in this version of inertia_rails" do
      test_resource_class.attributes :plans
      test_resource_class.inertia_prop :plans, once: {key: "active_plans", expires_in: 3600}

      resource = test_resource_class.new({plans: ["basic", "premium"]})
      result = resource.to_inertia

      expect(result["plans"]).to be_a(InertiaRails::OnceProp)
    end

    it "wraps scroll props with auto-detection" do
      test_resource_class.attributes :items
      test_resource_class.inertia_prop :items, scroll: true

      resource = test_resource_class.new({items: [1, 2, 3], scroll_meta: valid_page_meta})
      result = resource.to_inertia

      expect(result["items"]).to be_a(InertiaRails::ScrollProp)
    end

    it "wraps cache props with a string key", skip: !defined?(InertiaRails::CachedProp) && "CachedProp not available in this version of inertia_rails" do
      test_resource_class.attributes :items
      test_resource_class.inertia_prop :items, cache: "items_v1"

      resource = test_resource_class.new({items: [1, 2, 3]})
      result = resource.to_inertia

      expect(result["items"]).to be_a(InertiaRails::CachedProp)
    end

    it "wraps cache props with hash options", skip: !defined?(InertiaRails::CachedProp) && "CachedProp not available in this version of inertia_rails" do
      test_resource_class.attributes :items
      test_resource_class.inertia_prop :items, cache: {key: "items_v1", expires_in: 3600}

      resource = test_resource_class.new({items: [1, 2, 3]})
      result = resource.to_inertia

      expect(result["items"]).to be_a(InertiaRails::CachedProp)
    end

    it "raises when cache hash lacks a :key", skip: !defined?(InertiaRails::CachedProp) && "CachedProp not available in this version of inertia_rails" do
      test_resource_class.attributes :items
      test_resource_class.inertia_prop :items, cache: {expires_in: 3600}

      resource = test_resource_class.new({items: [1, 2, 3]})

      expect { resource.to_inertia }.to raise_error(ArgumentError, /cache: hash requires a :key/)
    end

    it "composes cache with optional", skip: !defined?(InertiaRails::CachedProp) && "CachedProp not available in this version of inertia_rails" do
      test_resource_class.attributes :items
      test_resource_class.inertia_prop :items, optional: {cache: "items_v1"}

      resource = test_resource_class.new({items: [1, 2, 3]})
      result = resource.to_inertia

      expect(result["items"]).to be_a(InertiaRails::OptionalProp)
      expect(result["items"].cached?).to be true
    end

    it "composes cache with defer", skip: !defined?(InertiaRails::CachedProp) && "CachedProp not available in this version of inertia_rails" do
      test_resource_class.attributes :items
      test_resource_class.inertia_prop :items, defer: {cache: {key: "items_v1", expires_in: 3600}}

      resource = test_resource_class.new({items: [1, 2, 3]})
      result = resource.to_inertia

      expect(result["items"]).to be_a(InertiaRails::DeferProp)
      expect(result["items"].cached?).to be true
    end

    %i[optional defer].each do |wrapper|
      it "reuses hash cache options for #{wrapper} props", skip: !defined?(InertiaRails::CachedProp) do
        test_resource_class.attributes :items
        test_resource_class.inertia_prop :items, wrapper => {cache: {key: "items_v1", expires_in: 3600}}
        resource = test_resource_class.new({items: [1, 2, 3]})

        2.times { expect(resource.to_inertia.fetch("items")).to be_cached }
      end
    end

    it "wraps attributes differently based on metadata" do
      test_resource_class.attributes :id, :name
      test_resource_class.inertia_prop :name, optional: true

      resource = test_resource_class.new({id: 1, name: "Test"})
      result = resource.to_inertia

      # id is wrapped in lazy proc (no metadata)
      expect(result["id"]).to be_a(Proc)
      expect(result["id"].call).to eq(1)

      # name is wrapped in InertiaRails prop (has metadata)
      expect(result["name"]).to be_a(InertiaRails::OptionalProp)
    end
  end

  describe "#as_json" do
    it "returns normal Alba serialization without wrapping" do
      test_resource_class.attributes :id, :name
      test_resource_class.inertia_prop :name, optional: true
      test_resource_class.attribute :count, inertia: :defer do |obj|
        obj[:value]
      end

      resource = test_resource_class.new({id: 1, name: "Test", value: 42})
      result = resource.as_json

      # All attributes are normal values, not wrapped
      expect(result["id"]).to eq(1)
      expect(result["name"]).to eq("Test")
      expect(result["count"]).to eq(42)

      # No InertiaRails props
      expect(result.values).to all(satisfy { |v| !v.is_a?(InertiaRails::BaseProp) })
    end
  end

  describe ".inertia_metadata" do
    it "returns empty metadata when no props are defined" do
      expect(test_resource_class.inertia_metadata).to be_empty
    end

    it "accumulates metadata from multiple definitions" do
      test_resource_class.inertia_prop :field1, optional: true
      test_resource_class.attribute :field2, inertia: :defer do |obj|
        obj[:value]
      end

      expect(test_resource_class.inertia_metadata.keys).to contain_exactly(:field1, :field2)
    end

    it "inherits metadata from parent class" do
      parent_class = Class.new do
        include Alba::Resource
        include Alba::Inertia::Resource

        attributes :parent_field
        inertia_prop :parent_field, optional: true
      end

      child_class = Class.new(parent_class) do
        attributes :child_field
        inertia_prop :child_field, defer: true
      end

      expect(child_class.inertia_metadata.keys).to contain_exactly(:parent_field, :child_field)
      expect(child_class.inertia_metadata[:parent_field]).to eq(optional: true)
      expect(child_class.inertia_metadata[:child_field]).to eq(defer: true)
    end

    it "allows child to override parent metadata" do
      parent_class = Class.new do
        include Alba::Resource
        include Alba::Inertia::Resource

        attributes :field
        inertia_prop :field, optional: true
      end

      child_class = Class.new(parent_class) do
        inertia_prop :field, defer: true
      end

      # Child's metadata should override parent's
      expect(child_class.inertia_metadata[:field]).to eq(defer: true)
    end
  end

  describe "prop declaration errors" do
    it "rejects misspelled types and conflicting wrappers before registering the field" do
      expect { test_resource_class.attribute(:typo, inertia: :optinal) { 1 } }
        .to raise_error(ArgumentError, /optinal/)
      expect { test_resource_class.attribute(:both, inertia: [:optional, :defer]) { 2 } }
        .to raise_error(ArgumentError, /optional.*defer/)
      expect(test_resource_class.inertia_metadata).to be_empty
      expect(test_resource_class.new({}).to_inertia).to be_empty
    end

    it "checks associations and separate declarations before replacing existing options" do
      test_resource_class.inertia_prop :items, optional: true
      expect { test_resource_class.has_many :items, inertia: {optional: true, merge: true} }
        .to raise_error(ArgumentError, /optional.*merge/)
      expect { test_resource_class.inertia_prop :items, defer: {gruop: "list"} }
        .to raise_error(ArgumentError, /gruop/)
      expect(test_resource_class.inertia_metadata.fetch(:items)).to eq(optional: true)
    end

    it "rejects options that would otherwise be dropped" do
      expect { test_resource_class.attribute(:title, inertia: "optional") { 1 } }
        .to raise_error(ArgumentError, /inertia:/)
      expect { test_resource_class.inertia_prop :items, defer: true, group: "feed" }
        .to raise_error(ArgumentError, /group/)
      expect { test_resource_class.inertia_prop :items, scroll: :meta, defer: {group: "feed"} }
        .to raise_error(ArgumentError, /scroll.*defer/)
      expect { test_resource_class.inertia_prop :items, scroll: {scroll: :meta, wraper: "data"} }
        .to raise_error(ArgumentError, /wraper/)
      expect { test_resource_class.inertia_prop :items, defer: {merge: true, deep_merge: true} }
        .to raise_error(ArgumentError, /merge.*deep_merge/)
      expect { test_resource_class.inertia_prop :items, defer: {merge: {match_on: "id"}} }
        .to raise_error(ArgumentError, /merge must be a boolean/)
      expect { test_resource_class.inertia_prop :items, scroll: {scroll: :meta, wrapper: "data"}, wrapper: "other" }
        .to raise_error(ArgumentError, /Conflicting scroll option: :wrapper/)
      expect { test_resource_class.inertia_prop :items, optional: {live: :lesson} }
        .to raise_error(ArgumentError, /live/)
    end

    it "leaves cache store options alone but rejects hidden prop types" do
      test_resource_class.inertia_prop :items, cache: {key: "x", namespace: "pages"}
      expect { test_resource_class.inertia_prop :items, cache: {key: "x", optional: true} }
        .to raise_error(ArgumentError, /optional/)
      expect { test_resource_class.inertia_prop :items, defer: {cache: {key: "x", live: :lesson}} }
        .to raise_error(ArgumentError, /live/)
    end

    it "does not count disabled prop types as conflicts" do
      test_resource_class.attribute(:name, inertia: {optional: false, defer: true}) { "A" }
      expect(test_resource_class.new({}).to_inertia.fetch("name")).to be_a(InertiaRails::DeferProp)
    end

    it "preserves the documented flat scroll wrapper and nested defer option" do
      test_resource_class.attribute(:items, inertia: {scroll: {scroll: :meta, defer: true}, wrapper: "data"}) { [] }
      prop = test_resource_class.new({meta: valid_page_meta}).to_inertia.fetch("items")
      expect(prop).to be_deferred
      expect(prop.with_merge_intent("append").appends_at_paths).to eq(["data"])
    end

    it "preserves merge paths without mutating the declaration during repeated renders" do
      paths = ["category"]
      test_resource_class.attribute(:items, inertia: {merge: {match_on: paths, prepend: {"data" => "id"}}}) { [] }
      2.times do
        prop = test_resource_class.new({}).to_inertia.fetch("items")
        expect(prop.prepends_at_paths).to eq(["data"])
        expect(prop.match_on).to eq(["category", "data.id"])
      end
      expect(paths).to eq(["category"])
    end
  end

  describe "inertia: option on attribute" do
    it "supports symbol format" do
      test_resource_class.attribute :name, inertia: :optional do |obj|
        obj[:name]
      end

      resource = test_resource_class.new({name: "Test"})
      result = resource.to_inertia

      expect(result["name"]).to be_a(InertiaRails::OptionalProp)
      expect(test_resource_class.inertia_metadata[:name]).to eq(optional: true)
    end

    it "supports hash format" do
      test_resource_class.attribute :stats, inertia: {defer: true} do |obj|
        obj[:data]
      end

      resource = test_resource_class.new({data: {foo: "bar"}})
      result = resource.to_inertia

      expect(result["stats"]).to be_a(InertiaRails::DeferProp)
    end

    it "supports hash with nested options" do
      test_resource_class.attribute :analytics, inertia: {defer: {merge: true, group: "test"}} do |obj|
        obj[:analytics]
      end

      resource = test_resource_class.new({analytics: [1, 2, 3]})
      result = resource.to_inertia

      expect(result["analytics"]).to be_a(InertiaRails::DeferProp)
      expect(test_resource_class.inertia_metadata[:analytics]).to eq(defer: {merge: true, group: "test"})
    end

    it "accepts a deferred scroll prop in array form" do
      test_resource_class.attribute(:items, inertia: [:scroll, :defer]) { [] }
      props = test_resource_class.new({scroll_meta: valid_page_meta}).to_inertia
      expect(props["items"]).to be_a(InertiaRails::ScrollProp).and be_deferred
    end

    it "supports scroll in symbol format" do
      test_resource_class.attribute :items, inertia: :scroll do |obj|
        obj[:items]
      end

      resource = test_resource_class.new({items: [1, 2, 3], scroll_meta: valid_page_meta})
      result = resource.to_inertia

      expect(result["items"]).to be_a(InertiaRails::ScrollProp)
      expect { result["items"].metadata.as_json }.not_to raise_error
      expect(test_resource_class.inertia_metadata[:items]).to eq(scroll: true)
    end

    it "supports scroll with metadata and page options" do
      test_resource_class.attribute :items, inertia: {
        scroll: valid_page_meta
      } do |obj|
        obj[:items]
      end

      resource = test_resource_class.new({items: [1, 2, 3]})
      result = resource.to_inertia

      expect(result["items"]).to be_a(InertiaRails::ScrollProp)
      expect { result["items"].metadata.as_json }.not_to raise_error
    end

    it "supports scroll with symbol metadata extractor" do
      test_resource_class.attribute :posts, inertia: {scroll: :pagination} do |obj|
        obj[:posts]
      end

      resource = test_resource_class.new({posts: [{id: 1}], pagination: valid_page_meta})
      result = resource.to_inertia

      expect(result["posts"]).to be_a(InertiaRails::ScrollProp)
      expect { result["posts"].metadata.as_json }.not_to raise_error
    end

    it "supports scroll with symbol metadata extractor in hash format" do
      test_resource_class.attribute :items, inertia: {scroll: {scroll: :meta, wrapper: "div"}} do |obj|
        obj[:items]
      end

      resource = test_resource_class.new({items: [1, 2, 3], meta: valid_page_meta})
      result = resource.to_inertia

      expect(result["items"]).to be_a(InertiaRails::ScrollProp)
      expect { result["items"].metadata.as_json }.not_to raise_error
    end

    it "supports scroll with proc metadata extractor" do
      test_resource_class.attribute :posts, inertia: {scroll: ->(obj) { obj[:pagination] }} do |obj|
        obj[:posts]
      end

      resource = test_resource_class.new({posts: [{id: 1}], pagination: valid_page_meta})
      result = resource.to_inertia

      expect(result["posts"]).to be_a(InertiaRails::ScrollProp)
      expect { result["posts"].metadata.as_json }.not_to raise_error
    end

    it "supports scroll with proc metadata extractor in hash format" do
      test_resource_class.attribute :items, inertia: {scroll: {scroll: ->(obj) { obj[:meta] }, wrapper: "ul"}} do |obj|
        obj[:items]
      end

      resource = test_resource_class.new({items: [1, 2, 3], meta: valid_page_meta})
      result = resource.to_inertia

      expect(result["items"]).to be_a(InertiaRails::ScrollProp)
      expect { result["items"].metadata.as_json }.not_to raise_error
    end

    it "supports scroll with proc that accesses object methods" do
      object_class = Struct.new(:items, :pagination_info)
      test_resource_class.attribute :items, inertia: {scroll: ->(obj) { obj.pagination_info }} do |obj|
        obj.items
      end

      obj = object_class.new([1, 2, 3], valid_page_meta)
      resource = test_resource_class.new(obj)
      result = resource.to_inertia

      expect(result["items"]).to be_a(InertiaRails::ScrollProp)
      expect { result["items"].metadata.as_json }.not_to raise_error
    end

    it "supports scroll with defer in flat format" do
      test_resource_class.attribute :items, inertia: {scroll: :pagination, defer: true} do |obj|
        obj[:items]
      end

      resource = test_resource_class.new({items: [1, 2, 3], pagination: valid_page_meta})
      result = resource.to_inertia

      expect(result["items"]).to be_a(InertiaRails::ScrollProp)
      expect(result["items"]).to be_deferred
      expect { result["items"].metadata.as_json }.not_to raise_error
    end

    it "supports scroll with defer and group in flat format" do
      test_resource_class.attribute :items, inertia: {scroll: :pagination, defer: true, group: "infinite"} do |obj|
        obj[:items]
      end

      resource = test_resource_class.new({items: [1, 2, 3], pagination: valid_page_meta})
      result = resource.to_inertia

      expect(result["items"]).to be_a(InertiaRails::ScrollProp)
      expect(result["items"]).to be_deferred
      expect(result["items"].group).to eq("infinite")
    end

    it "supports scroll with defer in nested hash format" do
      test_resource_class.attribute :items, inertia: {scroll: {scroll: :pagination, defer: true}} do |obj|
        obj[:items]
      end

      resource = test_resource_class.new({items: [1, 2, 3], pagination: valid_page_meta})
      result = resource.to_inertia

      expect(result["items"]).to be_a(InertiaRails::ScrollProp)
      expect(result["items"]).to be_deferred
      expect { result["items"].metadata.as_json }.not_to raise_error
    end

    it "supports scroll with defer and group in nested hash format" do
      test_resource_class.attribute :items, inertia: {scroll: {scroll: :pagination, defer: true, group: "stream"}} do |obj|
        obj[:items]
      end

      resource = test_resource_class.new({items: [1, 2, 3], pagination: valid_page_meta})
      result = resource.to_inertia

      expect(result["items"]).to be_a(InertiaRails::ScrollProp)
      expect(result["items"]).to be_deferred
      expect(result["items"].group).to eq("stream")
    end

    it "supports scroll with auto-detection and defer in flat format" do
      test_resource_class.attribute :items, inertia: {scroll: true, defer: true} do |obj|
        obj[:items]
      end

      resource = test_resource_class.new({items: [1, 2, 3], scroll_meta: valid_page_meta})
      result = resource.to_inertia

      expect(result["items"]).to be_a(InertiaRails::ScrollProp)
      expect(result["items"]).to be_deferred
    end

    it "supports once in symbol format", skip: !defined?(InertiaRails::OnceProp) && "OnceProp not available in this version of inertia_rails" do
      test_resource_class.attribute :plans, inertia: :once do |obj|
        obj[:plans]
      end

      resource = test_resource_class.new({plans: ["basic", "premium"]})
      result = resource.to_inertia

      expect(result["plans"]).to be_a(InertiaRails::OnceProp)
      expect(test_resource_class.inertia_metadata[:plans]).to eq(once: true)
    end

    it "supports once with hash options", skip: !defined?(InertiaRails::OnceProp) && "OnceProp not available in this version of inertia_rails" do
      test_resource_class.attribute :plans, inertia: {once: {key: "active_plans", expires_in: 3600}} do |obj|
        obj[:plans]
      end

      resource = test_resource_class.new({plans: ["basic", "premium"]})
      result = resource.to_inertia

      expect(result["plans"]).to be_a(InertiaRails::OnceProp)
      expect(test_resource_class.inertia_metadata[:plans]).to eq(once: {key: "active_plans", expires_in: 3600})
    end

    it "supports once: true shorthand", skip: !defined?(InertiaRails::OnceProp) && "OnceProp not available in this version of inertia_rails" do
      test_resource_class.attribute :plans, inertia: {once: true} do |obj|
        obj[:plans]
      end

      resource = test_resource_class.new({plans: ["basic", "premium"]})
      result = resource.to_inertia

      expect(result["plans"]).to be_a(InertiaRails::OnceProp)
    end
  end

  describe "inertia: option on association" do
    let(:nested_resource_class) do
      Class.new do
        include Alba::Resource

        attributes :id, :name
      end
    end

    it "supports symbol format on has_many" do
      test_resource_class.has_many :items, serializer: nested_resource_class, inertia: :optional

      resource = test_resource_class.new({items: [{id: 1, name: "Item 1"}]})
      result = resource.to_inertia

      expect(result["items"]).to be_a(InertiaRails::OptionalProp)
    end

    it "supports hash format on has_one" do
      test_resource_class.has_one :profile, serializer: nested_resource_class, inertia: {defer: true}

      resource = test_resource_class.new({profile: {id: 1, name: "Profile"}})
      result = resource.to_inertia

      expect(result["profile"]).to be_a(InertiaRails::DeferProp)
    end

    it "works with key option" do
      test_resource_class.has_many :items, serializer: nested_resource_class, key: :products, inertia: :optional

      resource = test_resource_class.new({items: [{id: 1, name: "Item 1"}]})
      result = resource.to_inertia

      expect(result["products"]).to be_a(InertiaRails::OptionalProp)
    end

    it "supports live streams on has_many associations", skip: !InertiaRails.respond_to?(:live) && "Live props require inertia_rails 3.24+" do
      test_resource_class.has_many :posts, serializer: nested_resource_class, inertia: {live: :chat_lesson}

      props = test_resource_class.new({posts: [{id: 1, name: "Hello"}], chat_lesson: "lesson-42"}).to_inertia
      prop = InertiaRails::PropEvaluator.new(self).call(props["posts"])
      expect(prop).to be_a(InertiaRails::LiveProp)
      expect(prop.call(self)).to eq([{"id" => 1, "name" => "Hello"}])
    end

    it "supports scroll on has_many association" do
      test_resource_class.has_many :posts, serializer: nested_resource_class, inertia: :scroll

      resource = test_resource_class.new({posts: [{id: 1, name: "Post 1"}], scroll_meta: valid_page_meta})
      result = resource.to_inertia

      expect(result["posts"]).to be_a(InertiaRails::ScrollProp)
      expect { result["posts"].metadata.as_json }.not_to raise_error
    end

    it "supports scroll with symbol metadata on association" do
      test_resource_class.has_many :posts, serializer: nested_resource_class, inertia: {scroll: :pagination}

      resource = test_resource_class.new({posts: [{id: 1, name: "Post 1"}], pagination: valid_page_meta})
      result = resource.to_inertia

      expect(result["posts"]).to be_a(InertiaRails::ScrollProp)
      expect { result["posts"].metadata.as_json }.not_to raise_error
    end

    it "supports scroll with proc metadata on association" do
      test_resource_class.has_many :items, serializer: nested_resource_class, inertia: {scroll: ->(obj) { obj[:meta] }}

      resource = test_resource_class.new({items: [{id: 1, name: "Item 1"}], meta: valid_page_meta})
      result = resource.to_inertia

      expect(result["items"]).to be_a(InertiaRails::ScrollProp)
      expect { result["items"].metadata.as_json }.not_to raise_error
    end

    it "supports scroll with symbol metadata and wrapper on association" do
      test_resource_class.has_many :posts, serializer: nested_resource_class, inertia: {scroll: {scroll: :pagination, wrapper: "section"}}

      resource = test_resource_class.new({posts: [{id: 1, name: "Post 1"}], pagination: valid_page_meta})
      result = resource.to_inertia

      expect(result["posts"]).to be_a(InertiaRails::ScrollProp)
      expect { result["posts"].metadata.as_json }.not_to raise_error
    end

    it "supports scroll with proc metadata and wrapper on association" do
      test_resource_class.has_many :items, serializer: nested_resource_class, inertia: {scroll: {scroll: ->(obj) { obj[:meta] }, wrapper: "div"}}

      resource = test_resource_class.new({items: [{id: 1, name: "Item 1"}], meta: valid_page_meta})
      result = resource.to_inertia

      expect(result["items"]).to be_a(InertiaRails::ScrollProp)
      expect { result["items"].metadata.as_json }.not_to raise_error
    end

    it "supports scroll with defer on has_many association" do
      test_resource_class.has_many :posts, serializer: nested_resource_class, inertia: {scroll: :pagination, defer: true}

      resource = test_resource_class.new({posts: [{id: 1, name: "Post 1"}], pagination: valid_page_meta})
      result = resource.to_inertia

      expect(result["posts"]).to be_a(InertiaRails::ScrollProp)
      expect(result["posts"]).to be_deferred
    end

    it "supports scroll with defer and group in nested hash on association" do
      test_resource_class.has_many :items, serializer: nested_resource_class, inertia: {scroll: {scroll: :meta, defer: true, group: "feed"}}

      resource = test_resource_class.new({items: [{id: 1, name: "Item 1"}], meta: valid_page_meta})
      result = resource.to_inertia

      expect(result["items"]).to be_a(InertiaRails::ScrollProp)
      expect(result["items"]).to be_deferred
      expect(result["items"].group).to eq("feed")
    end

    it "supports once on has_many", skip: !defined?(InertiaRails::OnceProp) && "OnceProp not available in this version of inertia_rails" do
      test_resource_class.has_many :plans, serializer: nested_resource_class, inertia: :once

      resource = test_resource_class.new({plans: [{id: 1, name: "Basic"}]})
      result = resource.to_inertia

      expect(result["plans"]).to be_a(InertiaRails::OnceProp)
    end

    it "supports once with options on has_one", skip: !defined?(InertiaRails::OnceProp) && "OnceProp not available in this version of inertia_rails" do
      test_resource_class.has_one :subscription, serializer: nested_resource_class, inertia: {once: {key: "user_subscription"}}

      resource = test_resource_class.new({subscription: {id: 1, name: "Premium"}})
      result = resource.to_inertia

      expect(result["subscription"]).to be_a(InertiaRails::OnceProp)
    end
  end

  describe "once prop composability", skip: !defined?(InertiaRails::OnceProp) && "OnceProp not available in this version of inertia_rails" do
    it "supports optional with once options", skip: !InertiaRails.method(:optional).parameters.any? { |type, _| type == :keyrest } && "InertiaRails.optional doesn't accept keyword arguments yet" do
      test_resource_class.attribute :settings, inertia: {optional: {once: true, key: "user_settings"}} do |obj|
        obj[:settings]
      end

      resource = test_resource_class.new({settings: {theme: "dark"}})
      result = resource.to_inertia

      expect(result["settings"]).to be_a(InertiaRails::OptionalProp)
      expect(result["settings"].once?).to be true
    end

    it "supports defer with once options" do
      test_resource_class.attribute :analytics, inertia: {defer: {group: "stats", once: true}} do |obj|
        obj[:analytics]
      end

      resource = test_resource_class.new({analytics: {views: 100}})
      result = resource.to_inertia

      expect(result["analytics"]).to be_a(InertiaRails::DeferProp)
      expect(result["analytics"].once?).to be true
    end

    it "supports merge with once options" do
      test_resource_class.attribute :items, inertia: {merge: {match_on: :id, once: true}} do |obj|
        obj[:items]
      end

      resource = test_resource_class.new({items: [{id: 1}]})
      result = resource.to_inertia

      expect(result["items"]).to be_a(InertiaRails::MergeProp)
      expect(result["items"].once?).to be true
    end
  end

  describe "transform_keys" do
    around do |example|
      Alba.inflector = :active_support
      example.run
      Alba.inflector = nil
    end

    it "transforms keys in to_inertia output" do
      test_resource_class.transform_keys :lower_camel
      test_resource_class.attributes :first_name, :last_name

      resource = test_resource_class.new({first_name: "John", last_name: "Doe"})
      result = resource.to_inertia

      expect(result.keys).to contain_exactly("firstName", "lastName")
    end

    it "transforms keys for inertia_prop attributes" do
      test_resource_class.transform_keys :lower_camel
      test_resource_class.attributes :first_name
      test_resource_class.inertia_prop :first_name, optional: true

      resource = test_resource_class.new({first_name: "John"})
      result = resource.to_inertia

      expect(result.keys).to contain_exactly("firstName")
      expect(result["firstName"]).to be_a(InertiaRails::OptionalProp)
    end
  end

  describe "auto-detection of pagination metadata with inertia: :scroll" do
    it "auto-detects scroll_meta attribute" do
      test_resource_class.attribute :items, inertia: :scroll do |obj|
        obj[:items]
      end

      resource = test_resource_class.new({items: [1, 2, 3], scroll_meta: valid_page_meta})
      result = resource.to_inertia

      expect(result["items"]).to be_a(InertiaRails::ScrollProp)
      expect { result["items"].metadata.as_json }.not_to raise_error
    end

    it "auto-detects pagy attribute when scroll_meta is not present" do
      test_resource_class.attribute :items, inertia: :scroll do |obj|
        obj[:items]
      end

      resource = test_resource_class.new({items: [1, 2, 3], pagy: valid_page_meta})
      result = resource.to_inertia

      expect(result["items"]).to be_a(InertiaRails::ScrollProp)
      expect { result["items"].metadata.as_json }.not_to raise_error
    end

    it "prefers scroll_meta over pagy when both are present" do
      test_resource_class.attribute :items, inertia: :scroll do |obj|
        obj[:items]
      end

      resource = test_resource_class.new({items: [1, 2, 3], scroll_meta: valid_page_meta, pagy: {bad: "meta"}})
      result = resource.to_inertia

      expect(result["items"]).to be_a(InertiaRails::ScrollProp)
      expect { result["items"].metadata.as_json }.not_to raise_error
    end

    it "raises error when no pagination metadata can be detected" do
      test_resource_class.attribute :items, inertia: :scroll do |obj|
        obj[:items]
      end

      resource = test_resource_class.new({items: [1, 2, 3]})

      expect { resource.to_inertia }.to raise_error(ArgumentError, /Unable to auto-detect pagination metadata/)
    end

    it "works with attribute definition" do
      test_resource_class.attribute :posts, inertia: :scroll do |obj|
        obj[:posts]
      end

      resource = test_resource_class.new({posts: [{id: 1}], scroll_meta: valid_page_meta})
      result = resource.to_inertia

      expect(result["posts"]).to be_a(InertiaRails::ScrollProp)
      expect { result["posts"].metadata.as_json }.not_to raise_error
    end

    it "works with has_many association" do
      nested_resource_class = Class.new do
        include Alba::Resource

        attributes :id, :name
      end

      test_resource_class.has_many :posts, serializer: nested_resource_class, inertia: :scroll

      resource = test_resource_class.new({posts: [{id: 1, name: "Post"}], scroll_meta: valid_page_meta})
      result = resource.to_inertia

      expect(result["posts"]).to be_a(InertiaRails::ScrollProp)
      expect { result["posts"].metadata.as_json }.not_to raise_error
    end
  end
end
