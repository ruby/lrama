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

  it "preserves kernel sizes and omits lookaheads only for unconditional reductions" do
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
