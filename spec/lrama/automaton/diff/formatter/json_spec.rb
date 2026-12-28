# frozen_string_literal: true

require_relative "helper"

RSpec.describe Lrama::Automaton::Diff::Formatter::Json do
  include_context "calc graph diff"

  it "serializes the graph metadata, summary and structured changes" do
    stub_const("Lrama::VERSION", "0.8.0")
    output = described_class.new(result, old_graph, new_graph).render
    expect(JSON.parse(output).fetch("format")).to eq("lrama-graph-diff")
    check_golden("json", output)
  end

  it "reports changed actions separately and marks missing v1 metadata as unknown" do
    old = build_graph("old.y", text: "%%\ns: 'x';")
    current = build_graph("new.y", text: "%%\ns: 'x' { log(); };")
    result = compare_graphs(old, current)
    output = described_class.new(result, old, current).render
    expect(JSON.parse(output).fetch("attributes")).to eq("action" => ["s: 'x'"])
    old.rule_info = nil
    result = compare_graphs(old, current)
    expect(result).not_to be_differs
    output = described_class.new(result, old, current).render
    expect(JSON.parse(output).fetch("attributes")).to be_nil
  end

  it "includes the complete snapshot node for added, removed, split and merged states" do
    path = fixture_path("ielr/merged_lookaheads.y")
    lalr = build_graph(path, ielr: false)
    ielr = build_graph(path, ielr: true)
    [[old_graph, new_graph, "added", "new"], [new_graph, old_graph, "removed", "old"],
     [lalr, ielr, "split", "new"], [ielr, lalr, "merged", "old"]].each do |old, current, status, side|
      diff = compare_graphs(old, current)
      states = JSON.parse(described_class.new(diff, old, current).render).fetch("states")
      one_sided = states.select { |state| state.fetch("status") == status }
      expect(one_sided).not_to be_empty

      source = side == "new" ? current : old
      nodes = JSON.parse(Lrama::Automaton::Snapshot.dump(source)).fetch("states")
      one_sided.each do |state|
        id = state.fetch("#{side}_id")
        expect(state.fetch("#{side}_node")).to eq(nodes.find { |node| node.fetch("id") == id })
      end
    end
  end
end
