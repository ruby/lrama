# frozen_string_literal: true

require_relative "../helper"

RSpec.describe Lrama::Automaton::Diff::TableRow do
  include AutomatonSpecHelper

  def row(source, pairs = nil, &select)
    graph = build_graph("input.y", text: source)
    node = select ? graph.states.find(&select) : graph.states.first
    described_class.new(graph).row(node, pairs)
  end

  it "maps shift and goto destinations and keeps unmatched destinations distinct" do
    source = "%%\ns: 'a';"
    expect(row(source)).to have_attributes(default: nil, shifts: { "'a'" => 1 }, gotos: { "s" => 2 })
    expect(row(source, { 1 => 1, 2 => 2 })).to eq(row(source))
    expect(row(source, { 2 => 2 })).not_to eq(row(source))
    expect(row(source, { 1 => 1 })).not_to eq(row(source))
  end

  it "compares generated targets after eliminating unit rules" do
    source = "%define lr.eliminate-unit-rules\n%%\ns: a; a: 'a'"
    expect(row(source)).not_to eq(row(source + " { $$ = $1; }"))
  end

  it "uses the first selected reduction for each token in a reduce/reduce conflict" do
    start = "%%\ns: a 'x' | b 'x' | a 'y' | b 'z';"
    expect(row(start + " a: %empty; b: %empty;").reductions).to include("'x'" => "a: ε")
    expect(row(start + " b: %empty; a: %empty;").reductions).to include("'x'" => "b: ε")
  end

  it "drops lookaheads absorbed by the default reduction" do
    source = "%%\ns: a 'x' | 'z'; a: %empty;"
    expect(row(source)).to eq(row(source.sub("'x'", "'y'")))
  end

  it "distinguishes an explicit nonassociative error from the default reduction" do
    source = " '<'\n%%\ns: s '<' s | 'n';"
    reduced = proc { |node| node.default_reduction == "s: s '<' s" }
    expect(row("%nonassoc" + source, &reduced)).not_to eq(row("%left" + source, &reduced))
  end

  it "accepts in the final state regardless of competing reductions" do
    final = proc { |node| node.reductions.any? { |r| r.rule.start_with?("$accept:") } }
    expect(row("%%\ns: 'n';", &final)).to eq(row("%%\ns: 'n' | s YYEOF;", &final))
  end
end
