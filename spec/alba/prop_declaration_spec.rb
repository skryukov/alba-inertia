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

  def resolve(props, **visit)
    InertiaRails::PropsResolver.new(props, evaluator: InertiaRails::PropEvaluator.new(self), visit: visit).resolve
  end

  it "merges at the named scroll wrapper with either declaration syntax", skip: !defined?(InertiaRails::PropEvaluator) do
    page.attribute(:flat, inertia: {scroll: :pagination, wrapper: "data"}) { {data: [1]} }
    page.attribute(:nested, inertia: {scroll: {scroll: :pagination, wrapper: "data"}}) { {data: [2]} }

    props, metadata = resolve(page.new({pagination: pagination}).to_inertia)

    expect(props).to eq(flat: {data: [1]}, nested: {data: [2]})
    expect(metadata.fetch(:mergeProps)).to contain_exactly("flat.data", "nested.data")
  end

  it "preserves errors raised by a pagination accessor" do
    record = Object.new
    def record.scroll_meta = raise("page calculation failed")
    page.attribute(:items, inertia: :scroll) { [] }

    expect { page.new(record).to_inertia }.to raise_error(RuntimeError, "page calculation failed")
  end
end
