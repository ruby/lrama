# frozen_string_literal: true

require_relative "../../helper"
require "lrama/automaton/diff/impact/table"
require "lrama/automaton/diff/impact/cover"
require "lrama/automaton/diff/impact/lookaheads"

RSpec.describe Lrama::Automaton::Diff::Impact::Lookaheads do
  include AutomatonSpecHelper

  def lookaheads(source, rule)
    graph = build_graph("test.y", text: source)
    table = Lrama::Automaton::Diff::Impact::Table.new(graph)
    node = graph.states.find { |n| n.reductions.any? { |r| r.rule == rule } }
    [described_class.new(table), node]
  end

  it "recovers the lookahead of an unconditional reduction through a nullable suffix" do
    rule = "x: 'x'"
    sets, node = lookaheads("%%\ns: a opt 'z'; a: x; x: 'x'; opt: %empty | 'y';", rule)
    expect(node.reductions.first.lookahead).to be_nil
    expect(sets.for_state(node.id).fetch(rule)).to contain_exactly("'y'", "'z'")
    expect(sets.explain(node.id, rule, "'z'")).to eq(
      ["x: 'x' -> lookback goto(0, x) -> includes goto(0, a) -> reads goto(3, opt) -> state 7 shifts 'z'", 0]
    )
    expect(sets.explain(node.id, rule, "'y'").first).not_to include("reads")
    expect(sets.explain(node.id, rule, "'x'")).to be_nil
    expect(sets.explain(node.id, rule, "missing")).to be_nil
  end

  it "prints report numbers when the parser omits unreachable states" do
    source = "%left 'a'\n%%\ns: 'b' t 'a' | 'b' 'a' u | 'c' v | 'd' v 'a'; t: %empty %prec 'a'; u: 'b' | 'd'; v: 'd' | 'd' 'e' | 'd' 'e' 'f';"
    rule = "v: 'd' 'e'"
    sets, node = lookaheads(source, rule)
    expect(node.id).not_to eq(node.report_id)
    expect(sets.for_state(node.id).fetch(rule)).to eq(node.reductions.first.lookahead)
    expect(sets.explain(node.id, rule, "'a'")).to eq(["v: 'd' 'e' -> lookback goto(3, v) -> state 8 shifts 'a'", 3])
  end
end
