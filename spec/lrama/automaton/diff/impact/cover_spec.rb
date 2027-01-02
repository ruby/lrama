# frozen_string_literal: true

require_relative "../../helper"
require "lrama/automaton/diff/impact/simulation"

RSpec.describe Lrama::Automaton::Diff::Impact::Cover do
  include AutomatonSpecHelper

  it "reproduces LALR lookaheads along identity paths, including nullable suffixes" do
    graph = build_graph(sample_path("parse.y"))
    source = Lrama::Automaton::Diff::Impact::Table.new(graph)
    cover = described_class.new(source) do |_, _, _, dest|
      described_class::Pair.new(source: dest, target: dest, width: 1)
    end
    expect(cover.pairs.size).to eq(graph.states.size)
    cover.pairs.each do |pair|
      tokens = Hash.new { |hash, key| hash[key] = [] }
      cover.reductions(pair) { |key, token| tokens[key] << token }
      source.nodes.fetch(pair.source).reductions.each do |reduction|
        next unless reduction.lookahead
        expect(tokens[reduction.rule].sort).to eq(reduction.lookahead)
      end
    end
  end
end
