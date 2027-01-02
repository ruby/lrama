# frozen_string_literal: true

require_relative "../../helper"
require "lrama/automaton/diff/impact/simulation"
require "lrama/automaton/diff/impact/examples"

RSpec.describe Lrama::Automaton::Diff::Impact::Examples do
  include AutomatonSpecHelper

  def examples(before, after)
    old, current = [before, after].map do |rules|
      graph = build_graph("example.y", text: "%token END_OF_INPUT 0\n%%\n#{rules}")
      Lrama::Automaton::Diff::Impact::Table.new(graph)
    end
    language = Lrama::Automaton::Diff::Impact::Simulation.new(old, current).compare
    described_class.new(old, current).find(language)
  end

  it "completes a prefix and checks the full input on both parsers" do
    expect(examples("s: 'a';", "s: 'a' | 'b' 'c';")).to contain_exactly(
      include(tokens: ["'b'", "'c'"], old: :reject, new: :accept, first_difference: 1,
              old_action: "error", new_action: "shift 'b'")
    )
  end

  it "shows the first different reduction even when both parsers accept" do
    expect(examples("s: a; a: 'a';", "s: b | 'x'; b: 'a';")).to include(
      include(tokens: ["'a'"], old: :accept, new: :accept, first_difference: 2,
              old_action: "reduce a: 'a'", new_action: "reduce b: 'a'")
    )
  end

  it "finishes unconditional reductions before reporting an unknown token" do
    expect(examples("s: a 'y'; a: 'x';", "s: a 'y' | a 'w'; a: 'x';")).to include(
      include(tokens: ["'x'", "'w'"], first_difference: 3, old_action: "error", new_action: "shift 'w'")
    )
  end

  it "keeps the empty input and excludes the explicit EOF marker" do
    expect(examples("s: %empty;", "s: 'x';")).to contain_exactly(
      include(tokens: [], old: :accept, new: :reject),
      include(tokens: ["'x'"], old: :reject, new: :accept)
    )
  end

  it "bounds and deduplicates examples across both directions" do
    results = examples("s: 'a' | 'b' | 'c' | 'd' | 'e' | 'f' | 'g';", "s: 'h';")
    expect(results.size).to eq(6)
    expect(results.map { |e| e[:tokens] }.uniq.size).to eq(6)
  end

  it "omits examples when replay cannot confirm a difference" do
    expect(examples("s: 'a';", "s: 'a' | error;")).to be_empty
  end
end
