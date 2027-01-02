# frozen_string_literal: true

require_relative "../../helper"
require "lrama/automaton/diff/impact/renaming"

RSpec.describe Lrama::Automaton::Diff::Impact::Renaming do
  include AutomatonSpecHelper

  def table(rules, ielr: false)
    graph = build_graph("test.y", text: "%token a b c d e f g h\n%%\n#{rules}\n%%\n", ielr: ielr)
    Lrama::Automaton::Diff::Impact::Table.new(graph)
  end

  def compare(old, new_rules)
    described_class.new(table(old), table(new_rules)).match
  end

  it "follows symbol labels through reordered states" do
    expect(compare("s: a | b;", "s: b | a;")).to eq({})
  end

  it "infers a bijection of nonterminals, even through recursive productions" do
    result = compare("s: x; x: a | x b;", "t: y; y: a | y b;")
    expect(result).to eq({"s" => "t", "x" => "y"})
  end

  it "infers renames when a disabled shift leaves states out of the parser" do
    text = "%token a b c d e\n%left a\n%%\ns: b t a | b a u | c v; t: %empty %prec a; u: b | d; v: d | d e;\n%%\n"
    old, renamed, reordered = [text, text.gsub("v", "w"), text.sub("d | d e", "d e | d")].map do |source|
      Lrama::Automaton::Diff::Impact::Table.new(build_graph("omitted.y", text: source))
    end
    expect(old.nodes.values.count { |node| node.report_id.nil? }).to be > 0
    expect(described_class.new(old, renamed).match).to eq({"v" => "w"})
    expect(described_class.new(old, reordered).match).to eq({})
  end

  it "infers renames of nonterminals whose unit rules are eliminated" do
    text = "%define lr.eliminate-unit-rules true\n%token a b\n%%\ns: x b; x: y; y: a;\n%%\n"
    before, after = [text, text.gsub("y;", "z;").sub("y:", "z:")].map do |source|
      Lrama::Automaton::Diff::Impact::Table.new(build_graph("unit.y", text: source))
    end
    expect(described_class.new(before, after).match).to eq({"y" => "z"})
  end

  it "infers renames of nonterminals whose reductions lose every conflict" do
    old = "s: y z b %prec b | s c | b s; x: %empty | b; y: b x b | b; z: s | x;"
    expect(compare(old, old.gsub(/\by\b/, "w"))).to eq({"y" => "w"})
  end

  it "rejects nonterminals that exchange existing names" do
    rules = "p: a; q: a;"
    expect(compare("s: b p | c q; #{rules}", "s: b q | c p; #{rules}")).to be_nil
    expect(compare("s: p | q; p: a; q: a;", "s: p | q; q: a; p: a;")).to be_nil
    expect(compare("s: b p | c q; #{rules}", "s: b x | c y; x: a; y: a;")).to eq({"p" => "x", "q" => "y"})
  end

  it "rejects rules with the same symbols that exchange places" do
    header = "%token A T C U\n%precedence LOW\n%precedence T\n%precedence HIGH\n%%\n"
    text = "#{header}s: x T | A T C | y U | z U; x: A %prec LOW | A %prec HIGH; y: A; z: A;\n%%\n"
    exchanged = text.sub("A %prec LOW | A %prec HIGH", "A %prec HIGH | A %prec LOW")
    old, current, renamed, both = [text, exchanged, text.gsub("x", "w"), exchanged.gsub("x", "w")].map do |source|
      Lrama::Automaton::Diff::Impact::Table.new(build_graph("duplicate.y", text: source))
    end
    expect(described_class.new(old, current).match).to be_nil
    expect(described_class.new(old, both).match).to be_nil
    expect(described_class.new(old, renamed).match).to eq({"x" => "w"})
  end

  it "rejects inconsistent renames and changes to terminal names" do
    expect(compare("s: a x | b x; x: c;", "s: a y | b z; y: c; z: c;")).to be_nil
    expect(compare("s: a;", "s: b;")).to be_nil
  end
end
