# frozen_string_literal: true

require_relative "helper"

RSpec.describe "Automaton::GraphBuilder" do
  include AutomatonSpecHelper

  it "records the calc report's initial kernel, goto and unconditional reduction" do
    graph = build_graph(sample_path("calc.y"))
    expect(graph.states.size).to eq(18)
    state = graph.states_by_id.fetch(0)
    expect(state).to have_attributes(id: 0, accessing_symbol: "YYEOF", kernel: ["$accept: • list YYEOF"])
    expect(state.transitions.map(&:to_h)).to eq([{ symbol: "list", kind: :goto, to: 1, selected: true }])
    expect(state.reductions.map(&:to_h)).to eq([{ rule: "list: ε", lookahead: nil, selected: nil }])
    expect(state.default_reduction).to eq("list: ε")
    expect(graph.symbols.find { |s| s.name == "YYEOF" }.display_name).to eq('"end of file"')
  end

  it "preserves snapshot IDs and default reductions when unreachable states are omitted from tables" do
    source = <<~GRAMMAR
      %left 'x'
      %%
      s: 'a' t 'x' | 'a' 'x' u;
      t: %empty %prec 'x';
      u: 'b' | v;
      v: 'b';
    GRAMMAR
    [false, true].each do |ielr|
      graph = build_graph("unreachable.y", text: source, ielr: ielr)
      kept = build_graph("unreachable.y", text: source, ielr: ielr, defines: { "lr.keep-unreachable-state" => "true" })
      expect(graph.states).to eq(kept.states)
      expect(graph.states.map(&:default_reduction)).to include("u: v")
    end
  end

  it "lists the earlier rule first in a reduce/reduce conflict" do
    priorities = ["a: 'x'", "b: ε"]
    { "a: 'x'; b: %empty;" => priorities, "b: %empty; a: 'x';" => priorities.reverse }.each do |rules, expected|
      graph = build_graph("order.y", text: "%%\ns: a | 'x' b; #{rules}")
      conflicts = graph.states.flat_map(&:conflicts)
      expect(conflicts.size).to eq(1)
      expect(conflicts.first).to have_attributes(type: :reduce_reduce, symbols: ["YYEOF"], rules: expected)
    end
  end

  it "retains the accept rule alongside an EOF reduction in LALR and IELR" do
    [false, true].each do |ielr|
      graph = build_graph("accept.y", text: "%%\nstart: start YYEOF | 'a';", ielr: ielr)
      state = graph.states.find { |node| node.reductions.size == 2 }
      expect(state.reductions.map(&:to_h)).to eq([
        { rule: "$accept: start YYEOF", lookahead: nil, selected: nil },
        { rule: "start: start YYEOF", lookahead: ["YYEOF"], selected: ["YYEOF"] },
      ])
    end
  end

  it "preserves kernel sizes and conditional lookaheads in split IELR states" do
    path = fixture_path("ielr/multiple_predecessor_lookaheads.y")
    pipeline = Lrama::Pipeline.new
    grammar = pipeline.build_grammar(File.read(path), path)
    states = pipeline.compute_states(grammar, ielr: true)
    graph = Lrama::Automaton::GraphBuilder.build(states, grammar, lr_type: :ielr, grammar_file: path, defines: {})
    expect(graph.states.count(&:split_from)).to eq(2)
    states.states.zip(graph.states).each do |state, node|
      expect(node.kernel.size).to eq(state.kernels.size)
      node.reductions.each do |reduction|
        unconditional = state.reduces.size == 1 && state.term_transitions.empty?
        expect(reduction.lookahead.nil?).to eq(unconditional)
        expect(reduction.selected.nil?).to eq(unconditional)
      end
    end
  end
end
