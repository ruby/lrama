# frozen_string_literal: true

require_relative "helper"

RSpec.describe Lrama::Automaton::Diff::Formatter::Dot do
  include_context "calc graph diff"

  it "draws the changed states and adjacent states from both graphs" do
    check_golden("dot", described_class.new(result, old_graph, new_graph, context: 1).render)
  end

  it "draws both destinations of a retargeted edge and limits the neighborhood" do
    graph = build_graph(fixture_path("automaton/dot_labels.y"))
    edited = Lrama::Automaton::Snapshot.load(Lrama::Automaton::Snapshot.dump(graph))
    first, second = edited.states.first.transitions
    old_target = first.to
    first.to = second.to
    diff = compare_graphs(graph, edited)

    nearby = described_class.new(diff, graph, edited, context: 1).render
    expect(nearby.lines).to include(a_string_matching(/n0 -> n#{old_target} .*color="red", style="dashed"/))
    expect(nearby.lines).to include(a_string_matching(/n0 -> n#{second.to} .*color="orange"/))

    changed = described_class.new(diff, graph, edited, context: 0).render
    expect(changed).to include("n0 [label")
    expect(changed).not_to include(" -> ", "n#{old_target} [label", "n#{second.to} [label")
  end

  it "escapes grammar symbols in node and edge labels" do
    graph = build_graph(fixture_path("automaton/dot_labels.y"))
    same = compare_graphs(graph, graph)
    output = described_class.new(same, graph, graph, context: -1).render
    expect(output).to include(%q(label="'\"'"), %q(label="'\\\\\\\\'"))
    expect(described_class.new(same, graph, graph, context: 1).render).not_to include("label=")
  end
end
