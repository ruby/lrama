# frozen_string_literal: true

require_relative "helper"

RSpec.describe Lrama::Automaton::Diff::Formatter::Json do
  include_context "calc graph diff"

  it "serializes the graph metadata, summary and structured changes" do
    stub_const("Lrama::VERSION", "0.8.0")
    output = described_class.new(result).render
    expect(JSON.parse(output).fetch("format")).to eq("lrama-graph-diff")
    check_golden("json", output)
  end
end
