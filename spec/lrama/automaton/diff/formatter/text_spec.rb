# frozen_string_literal: true

require_relative "helper"

RSpec.describe Lrama::Automaton::Diff::Formatter::Text do
  include_context "calc graph diff"

  it "reports state matches, transitions and lookaheads in state order" do
    check_golden("txt", described_class.new(result, old_graph, new_graph, color: false).render)
  end

  it "applies color without changing the report text" do
    colored = described_class.new(result, old_graph, new_graph, color: true).render
    plain = described_class.new(result, old_graph, new_graph, color: false).render
    expect(colored).to include("\e[32m", "\e[33m")
    expect(colored.gsub(/\e\[\d+m/, "")).to eq(plain)
  end

  it "omits unchanged states from the details" do
    same = compare_graphs(old_graph, old_graph)
    output = described_class.new(same, old_graph, old_graph, color: false).render
    expect(output).to include("unchanged 18")
    expect(output).not_to match(/^State /)
  end
end
