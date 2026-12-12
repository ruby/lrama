# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Interpreter CST" do
  it "keeps unit rules in the tree when the C parser skips their reductions" do
    pipeline = Lrama::Pipeline.new
    grammar = pipeline.build_grammar(<<~GRAMMAR, "unit.y")
      %define lr.eliminate-unit-rules
      %%
      start: term ;
      term: 'a' ;
    GRAMMAR
    states = pipeline.compute_states(grammar)
    interpreter = Lrama::Interpreter.new(grammar, states, Lrama::Context.new(states))

    tree = interpreter.parse(["'a'"]).cst
    expect(tree.symbol.name).to eq("start")
    expect(tree.children.first.symbol.name).to eq("term")
    expect(grammar.eliminate_unit_rules?).to be(true)
  end

  it "preserves left and right associativity in the tree" do
    pipeline = Lrama::Pipeline.new
    grammar = pipeline.build_grammar(<<~GRAMMAR, "associativity.y")
      %token NUM
      %left '-'
      %right '^'
      %%
      expr: NUM | expr '-' expr | expr '^' expr;
    GRAMMAR
    states = pipeline.compute_states(grammar)
    interpreter = Lrama::Interpreter.new(grammar, states, Lrama::Context.new(states))

    left = interpreter.parse(%w[NUM '-' NUM '-' NUM]).cst
    right = interpreter.parse(%w[NUM '^' NUM '^' NUM]).cst
    expect(left.children.first.children.map { |child| child.symbol.name }).to eq(%w[expr '-' expr])
    expect(right.children.last.children.map { |child| child.symbol.name }).to eq(%w[expr '^' expr])
    expect(right.children[1]).to have_attributes(symbol: have_attributes(name: "'^'"), position: 2)
  end

  it "omits midrule nodes by default and keeps them when requested" do
    interpreter = Lrama::Interpreter.load(fixture_path("integration/typed_midrule_actions.y"))
    tokens = %w[NUM NUM '+']

    expect(interpreter.parse(tokens).cst.children.first.children.map { |child| child.symbol.name }).to eq(%w[expr expr '+'])
    tree = interpreter.parse(tokens, show_midrule: true).cst
    expect(tree.children.first.children.map { |child| child.symbol.name }).to eq(%w[expr expr @1 '+'])
  end
end
