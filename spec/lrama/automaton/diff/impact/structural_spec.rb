# frozen_string_literal: true

require_relative "../../helper"
require "lrama/automaton/diff/impact/simulation"

RSpec.describe Lrama::Automaton::Diff::Impact::Simulation, "structural reference" do
  include AutomatonSpecHelper

  def compare(old, current)
    before, after = [old, current].map do |rules|
      source = rules.include?("%%") ? rules : "%%\n#{rules}"
      graph = build_graph("input.y", text: "%token a b c d\n#{source}")
      Lrama::Automaton::Diff::Impact::Table.new(graph)
    end
    described_class.new(before, after).compare
  end

  it "keeps the named verdict when a new unit rule factors out an alternative" do
    result = compare("s: a b | c;", "s: x | c; x: a b;")
    expect(result[:verdict]).to eq("changed")
    expect(result[:reference]).to include(mode: :unit, verdict: "equivalent", ignored_new: ["s: x"], ignored_old: [])
    expect(result[:reference][:paired]).to include(["s: a b", "x: a b"])
  end

  it "pairs reductions even if the new nonterminal is used outside the unit rule" do
    result = compare("s: a b | c;", "s: x | c | d x; x: a b;")
    expect(result[:reference]).to include(mode: :structural, verdict: "extension")
    expect(result[:reference][:paired]).to include(["s: a b", "x: a b"])
  end

  it "matches parameterized expansions after adding an argument by their table actions" do
    old = "%rule wrapped(X): X;\n%%\ns: wrapped(a) | b;"
    current = "%rule wrapped(X, Y): X | Y;\n%%\ns: wrapped(a, c) | b;"
    result = compare(old, current)
    expect(result[:verdict]).to eq("changed")
    expect(result[:reference]).to include(verdict: "extension")
    expect(result[:reference][:paired]).to include(["wrapped_a: a", "wrapped_a_c: a"])
  end

  it "allows an extra midrule action only if the parser can still shift the same tokens" do
    result = compare("s: a b;", "s: a { step(); } b;")
    expect(result[:reference]).to include(mode: :empty, verdict: "equivalent", ignored_old: [])
    expect(result[:reference][:ignored_new].one?).to be(true)
    expect(compare("s: a b;", "s: a { step(); } c;")).not_to have_key(:reference)
  end

  it "accounts for a forced empty reduction before the first token" do
    expect(compare("s: a;", "s: x a; x: %empty;")[:reference]).to include(verdict: "equivalent")
  end

  it "rejects an extra wrapping reduction that changes stack width" do
    expect(compare("s: a b;", "s: x b; x: a;")).not_to have_key(:reference)
  end

  it "skips structural pairing if generated transitions bypass unit reductions" do
    old = "%define lr.eliminate-unit-rules true\n%%\ns: x; x: a;"
    result = compare(old, old.sub("x: a;", "x: a { step(); };"))
    expect(result[:verdict]).to eq("changed")
    expect(result).not_to have_key(:reference)
  end
end
