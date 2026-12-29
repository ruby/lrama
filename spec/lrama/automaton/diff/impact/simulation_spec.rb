# frozen_string_literal: true

require_relative "../../helper"
require "lrama/automaton/diff/impact/simulation"

RSpec.describe Lrama::Automaton::Diff::Impact::Simulation do
  include AutomatonSpecHelper

  def table(rules, ielr: false)
    graph = build_graph("test.y", text: "%token a b c d e f g h\n%%\n#{rules}\n%%\n", ielr: ielr)
    Lrama::Automaton::Diff::Impact::Table.new(graph)
  end

  def compare(old, new_rules, mode: :named)
    described_class.new(table(old), table(new_rules), mode: mode).compare
  end

  it "follows symbol labels through reordered states" do
    expect(compare("s: a | b;", "s: b | a;")).to include(verdict: "identical", renames: {})
  end

  it "infers a bijection of nonterminals, even through recursive productions" do
    result = compare("s: x; x: a | x b;", "t: y; y: a | y b;")
    expect(result).to include(verdict: "renamed", renames: {"s" => "t", "x" => "y"})
    expect(result[:forward]).to be_empty
  end

  it "infers renames when a disabled shift leaves states out of the parser" do
    text = "%token a b c d e\n%left a\n%%\ns: b t a | b a u | c v; t: %empty %prec a; u: b | d; v: d | d e;\n%%\n"
    old, renamed, reordered = [text, text.gsub("v", "w"), text.sub("d | d e", "d e | d")].map do |source|
      Lrama::Automaton::Diff::Impact::Table.new(build_graph("omitted.y", text: source))
    end
    expect(old.nodes.values.count { |node| node.report_id.nil? }).to be > 0
    expect(described_class.new(old, renamed).compare).to include(verdict: "renamed", renames: {"v" => "w"})
    expect(described_class.new(old, reordered).compare).to include(verdict: "identical", renames: {})
  end

  it "infers renames of nonterminals whose unit rules are eliminated" do
    text = "%define lr.eliminate-unit-rules true\n%token a b\n%%\ns: x b; x: y; y: a;\n%%\n"
    before, after = [text, text.gsub("y;", "z;").sub("y:", "z:")].map do |source|
      Lrama::Automaton::Diff::Impact::Table.new(build_graph("unit.y", text: source))
    end
    expect(described_class.new(before, after).compare).to include(verdict: "renamed", renames: {"y" => "z"})
  end

  it "infers renames of nonterminals whose reductions lose every conflict" do
    old = "s: y z b %prec b | s c | b s; x: %empty | b; y: b x b | b; z: s | x;"
    expect(compare(old, old.gsub(/\by\b/, "w"))).to include(verdict: "renamed", renames: {"y" => "w"})
  end

  it "rejects inconsistent renames and changes to terminal names" do
    expect(compare("s: a x | b x; x: c;", "s: a y | b z; y: c; z: c;")[:verdict]).to eq("changed")
    expect(compare("s: a;", "s: b;")[:verdict]).to eq("changed")
  end

  it "distinguishes extra error recovery paths from a change to accepted inputs" do
    expect(compare("s: a;", "s: a | error;")[:verdict]).to eq("equivalent")
  end

  it "reports when the lexer runs before an action that previously ran unconditionally" do
    result = compare("s: a { x(); };", "s: a { x(); } | a b;")
    expect(result).to include(verdict: "extension", forward: [])
    expect(result[:reverse]).to include(include(symbol: "b", path: ["a"], expected: "shift", actual: "reduce s: a"))
    expect(result[:timing]).to contain_exactly(include(reads_before_reduce: "NEW", rule: "s: a", action: true))
  end

  it "refines lookaheads when a deletion merges states and introduces a reduce/reduce conflict" do
    old = "s: a x | b u c | b v d; x: y e | f g; y: u d | v h; u: f; v: f;"
    result = compare(old, old.sub(" | f g", ""))
    expect(result).to include(verdict: "restriction", reverse: [])
    expect(compare(old, old.sub(" | f g", ""), mode: :empty)[:verdict]).to eq("restriction")
    expect(result[:forward]).to contain_exactly(
      include(path: %w[a f], symbol: "g", expected: "shift", actual: "error"),
      include(path: %w[b f], symbol: "d", expected: "reduce v: f", actual: "reduce u: f")
    )
  end

  it "compares optimized transitions even when no unit reduction remains on the LR path" do
    text = "%define lr.eliminate-unit-rules true\n%token a\n%%\ns: x; x: a;\n%%"
    before, after = [text, text.sub("x: a;", "x: a { action(); };")].map do |source|
      Lrama::Automaton::Diff::Impact::Table.new(build_graph("unit.y", text: source))
    end
    expect(described_class.new(before, before).compare[:verdict]).to eq("identical")
    expect(described_class.new(before, after).compare[:verdict]).to eq("changed")
    expect { described_class.new(before, after, mode: :unit).compare }.to raise_error(ArgumentError, /eliminated/)
  end

  it "preserves inputs in only one direction when IELR splits a conflicting LALR state" do
    rules = "s: a x d | b x e | a y e | b y d; x: c; y: c;"
    result = described_class.new(table(rules), table(rules, ielr: true)).compare
    expect(result[:verdict]).to eq("extension")
  end

  it "can ignore one-sided unit reductions when factoring an alternative" do
    old = "s: a b | c;"
    new_rules = "s: x | c; x: a b;"
    expect(compare(old, new_rules)[:verdict]).to eq("changed")
    result = compare(old, new_rules, mode: :unit)
    expect(result).to include(verdict: "equivalent", ignored_new: ["s: x"], ignored_old: [])
    expect(result[:paired]).to include(["s: a b", "x: a b"])
    expect(compare(old, new_rules, mode: :structural)[:verdict]).to eq("equivalent")
  end

  it "matches reductions by structure even if the new symbol also occurs outside the unit rule" do
    old = "s: a b | c;"
    new_rules = "s: x | c | d x; x: a b;"
    expect(compare(old, new_rules, mode: :unit)[:verdict]).to eq("changed")
    expect(compare(old, new_rules, mode: :structural)[:verdict]).to eq("extension")
  end

  it "checks the stack width after inserting a midrule action" do
    old = "s: a b;"
    new_rules = "s: a { step(); } b;"
    expect(compare(old, new_rules, mode: :structural)[:verdict]).to eq("changed")
    result = compare(old, new_rules, mode: :empty)
    expect(result).to include(verdict: "equivalent", ignored_old: [])
    expect(result[:ignored_new].one?).to be(true)
    expect(compare(old, "s: a { step(); } c;", mode: :empty)[:verdict]).to eq("changed")
  end

  it "handles a forced empty reduction before the first token" do
    result = compare("s: a;", "s: x a; x: %empty;", mode: :empty)
    expect(result[:verdict]).to eq("equivalent")
  end

  it "does not permit an extra wrapping reduction to pop a different number of symbols" do
    result = compare("s: a b;", "s: x b; x: a;", mode: :empty)
    expect(result[:verdict]).to eq("changed")
  end
end
