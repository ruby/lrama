# frozen_string_literal: true

require_relative "../helper"

RSpec.describe Lrama::Automaton::Diff::Matcher do
  include AutomatonSpecHelper

  let(:base) { build_graph(fixture_path("automaton/calc_base.y")) }
  let(:modified) { build_graph(fixture_path("automaton/calc_mod.y")) }

  def match_counts(matching)
    matching.kinds.values.group_by(&:itself).transform_values(&:size)
  end

  it "pairs identical kernels, giving the initial state its own match kind" do
    matching = described_class.new(base, base).match
    expect(match_counts(matching)).to eq(initial: 1, kernel: 17)
    expect(matching.pairs).to eq((0...18).map { |id| [id, id] }.to_h)
  end

  it "pairs changed kernels by access path" do
    matching = described_class.new(base, modified).match
    expect(match_counts(matching)).to eq(initial: 1, kernel: 11, path: 6)
    expect(matching.unmatched_old).to be_empty
    expect(matching.unmatched_new.size).to eq(4)
  end

  it "only runs the selected matching stages" do
    matching = described_class.new(base, modified, stages: [:kernel]).match
    expect(match_counts(matching)).to eq(initial: 1, kernel: 11)
    expect(matching.unmatched_old.size).to eq(6)
  end

  { "merged_lookaheads" => 1, "multiple_predecessor_lookaheads" => 2 }.each do |name, count|
    it "recognizes split and merged states in #{name}" do
      path = fixture_path("ielr/#{name}.y")
      lalr = build_graph(path, ielr: false)
      ielr = build_graph(path, ielr: true)
      forward = described_class.new(lalr, ielr).match
      reverse = described_class.new(ielr, lalr).match
      expect(forward.split.size).to eq(count)
      expect(reverse.merged).to eq(forward.split)
      expect(forward.unmatched_new).to be_empty
    end
  end

  def kernel_graph(*kernels)
    nodes = kernels.each_with_index.map do |items, id|
      Lrama::Automaton::Node.new(id: id, kernel: items, transitions: [], reductions: [])
    end
    Lrama::Automaton::Graph.new(states: nodes)
  end

  it "matches equal symbol sequences across one-sided branches and renumbering" do
    old = kernel_graph([], [], [], [])
    current = kernel_graph([], [], [], [], [])
    edge = Lrama::Automaton::Transition
    old.states[0].transitions = [edge.new(symbol: "b", to: 1), edge.new(symbol: "d", to: 2)]
    old.states[2].transitions = [edge.new(symbol: "x", to: 3)]
    current.states[0].transitions = [edge.new(symbol: "a", to: 1), edge.new(symbol: "d", to: 4)]
    current.states[1].transitions = [edge.new(symbol: "x", to: 3)]
    current.states[4].transitions = [edge.new(symbol: "x", to: 2)]

    pairs = { 0 => 0, 2 => 4, 3 => 2 }
    expect(described_class.new(old, current, stages: [:path]).match.pairs).to eq(pairs)
    expect(described_class.new(current, old, stages: [:path]).match.pairs).to eq(pairs.invert)
  end

  it "uses per-rule lookaheads to pair isocores without a common access path" do
    old = kernel_graph([], %w[x], %w[x])
    new_graph = kernel_graph([], %w[x], %w[x])
    [old, new_graph].each do |graph|
      graph.states.drop(1).each do |node|
        node.reductions = ["first", "second"].each_with_index.map do |rule, i|
          token = (node.id + i).even? ? "a" : "b"
          Lrama::Automaton::Reduction.new(rule: rule, lookahead: [token])
        end
      end
    end
    new_graph.states[1].id, new_graph.states[2].id = 2, 1
    matching = described_class.new(old, new_graph).match
    expect(matching.pairs).to eq(0 => 0, 1 => 2, 2 => 1)
    expect(match_counts(matching)).to eq(initial: 1, isocore: 2)
  end

  it "breaks similarity ties by state id, irrespective of the input order" do
    old = kernel_graph([], %w[x a], %w[x b])
    new_graph = kernel_graph([], %w[x c], %w[x d])
    new_graph.states.reverse!
    matcher = described_class.new(old, new_graph, similarity: 0.3)
    expect(matcher.match.kinds).to eq(0 => :initial, 1 => :similar, 2 => :similar)
    expect(matcher.match.pairs).to eq(0 => 0, 1 => 1, 2 => 2)
    expect(described_class.new(old, new_graph, similarity: 0.4).match.pairs).to eq(0 => 0)
  end

  it "matches disjoint kernels by state id after higher scores at a zero threshold" do
    old = kernel_graph([], %w[x], %w[y], %w[z])
    new_graph = kernel_graph([], %w[a], %w[x], %w[b])
    new_graph.states.reverse!
    matching = described_class.new(old, new_graph, stages: [:similar], similarity: 0.0).match
    expect(matching.pairs).to eq(0 => 0, 1 => 2, 2 => 1, 3 => 3)
  end

  it "counts disjoint kernels toward the candidate limit at a zero threshold" do
    stub_const("Lrama::Automaton::Diff::Matcher::CANDIDATE_LIMIT", 1)
    old = kernel_graph([], %w[x])
    new_graph = kernel_graph([], %w[a], %w[b])
    matcher = described_class.new(old, new_graph, stages: [:similar], similarity: 0.0)
    expect { @matching = matcher.match }.to output(/similarity.*limit/i).to_stderr
    expect(@matching.pairs).to eq(0 => 0)
  end

  it "skips the entire similarity stage when the number of candidate pairs exceeds its limit" do
    stub_const("Lrama::Automaton::Diff::Matcher::CANDIDATE_LIMIT", 1)
    graph = kernel_graph([], %w[x a], %w[x b])
    matcher = described_class.new(graph, graph, stages: [:similar])
    expect { @matching = matcher.match }.to output(/similarity.*limit/i).to_stderr
    expect(@matching.pairs).to eq(0 => 0)
  end
end
