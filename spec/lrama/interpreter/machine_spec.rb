# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Lrama::Interpreter" do
  let(:calculator) { Lrama::Interpreter.load(fixture_path("integration/calculator.y")) }
  let(:nonassoc) { Lrama::Interpreter.load(fixture_path("interpreter/nonassoc.y")) }

  it "can skip the CST while preserving the result and trace" do
    events = []
    result = calculator.parse(%w[NUM], build_cst: false) { |event| events << event }

    expect(result).to have_attributes(outcome: :accept, cst: nil)
    expect(events.last).to be_a(Lrama::Interpreter::Event::Accept)
    expect(calculator.parse(%w[NUM NUM], build_cst: false)).to eq(calculator.parse(%w[NUM NUM]))
  end

  it "shifts the input and reduces in precedence order" do
    events = []
    result = calculator.parse(%w[NUM '+' NUM '*' NUM]) { |event| events << event }

    expect(result.outcome).to eq(:accept)
    expect(events.grep(Lrama::Interpreter::Event::Shift).map(&:position)).to eq([1, 2, 3, 4, 5, 6])
    reductions = events.grep(Lrama::Interpreter::Event::Reduce).map { |event| event.rule.rhs.map(&:name) }
    expect(reductions).to eq([%w[NUM], %w[NUM], %w[NUM], %w[expr '*' expr], %w[expr '+' expr], %w[expr]])
    expect(events.last).to be_a(Lrama::Interpreter::Event::Accept)
  end

  it "keeps the lookahead position through default reductions" do
    events = []
    result = calculator.parse(%w[NUM NUM]) { |event| events << event }

    expect(result).to have_attributes(outcome: :reject, position: 2, lookahead: have_attributes(name: "NUM"))
    expect(events.grep(Lrama::Interpreter::Event::Reduce).map { |event| event.rule.lhs.name }).to eq(%w[expr program])
    expect(events.last).to have_attributes(stack: result.stack, position: 2)
  end

  it "rejects a nonassociative chain and excludes the explicit error from expected tokens" do
    result = nonassoc.parse(%w[NUM '<' NUM '<' NUM])

    expect(result).to have_attributes(outcome: :reject, position: 4, lookahead: have_attributes(name: "'<'"))
    expect(result.expected.map(&:name)).not_to include("'<'", "YYerror")
  end

  it "rejects the error token even where the grammar can shift it" do
    expect(nonassoc.parse(%w[error])).to have_attributes(outcome: :reject, position: 1)
  end

  it "accepts a finite tree of empty reductions at the same input position" do
    pipeline = Lrama::Pipeline.new
    rules = 8.times.map { |i| "s#{i}: s#{i + 1} s#{i + 1} ;" }
    grammar = pipeline.build_grammar("%%\n#{rules.join("\n")}\ns8: %empty ;", "nullable.y")
    states = pipeline.compute_states(grammar)
    interpreter = Lrama::Interpreter.new(grammar, states, Lrama::Context.new(states))

    expect(interpreter.parse([]).outcome).to eq(:accept)
  end

  it "stops a cycle of reductions without consuming input" do
    pipeline = Lrama::Pipeline.new
    grammar = pipeline.build_grammar("%start s\n%%\nx: x | 'a' ; s: x ;", "cycle.y")
    states = pipeline.compute_states(grammar)
    interpreter = Lrama::Interpreter.new(grammar, states, Lrama::Context.new(states))

    expect { interpreter.parse(["'a'"]) }.to raise_error(Lrama::Interpreter::Machine::TableError, /token 2/)
  end

  it "finishes reducing a deep right-recursive stack at EOF" do
    pipeline = Lrama::Pipeline.new
    grammar = pipeline.build_grammar("%%\ninput: '+' input | %empty;", "recursive.y")
    states = pipeline.compute_states(grammar)
    interpreter = Lrama::Interpreter.new(grammar, states, Lrama::Context.new(states))

    expect(interpreter.parse(Array.new(1_000, "'+'")).outcome).to eq(:accept)
  end

  it "classifies an exhausted prefix separately from an explicit EOF or an unexpected token" do
    events = []
    prefix = calculator.parse(%w[NUM '+'], eof: false) { |event| events << event }

    expect(prefix).to have_attributes(outcome: :incomplete, cst: nil, position: nil)
    expect(events.grep(Lrama::Interpreter::Event::Reject)).to be_empty
    expect(calculator.parse(%w[NUM '+' YYEOF], eof: false)).to have_attributes(outcome: :reject, position: 3)
    expect(calculator.parse(%w[NUM '+' ')'], eof: false)).to have_attributes(outcome: :reject, position: 3)
  end

  it "discards reductions made only by a failed EOF probe" do
    events = []
    result = calculator.parse(%w['(' NUM '+' NUM], eof: false) { |event| events << event }

    expect(result.outcome).to eq(:incomplete)
    reductions = events.grep(Lrama::Interpreter::Event::Reduce)
    expect(reductions.map { |event| event.rule.rhs.map(&:name) }).to eq([%w[NUM], %w[NUM]])
    expect(result.stack.last).to eq(reductions.last.goto_state)
  end

  it "keeps the reductions from a successful EOF probe for the CST and trace" do
    tokens = %w[NUM]
    events = []
    result = calculator.parse(tokens, eof: false) { |event| events << event }

    expect(result).to have_attributes(outcome: :accept, cst: calculator.parse(tokens).cst)
    expect(events.last).to be_a(Lrama::Interpreter::Event::Accept)
  end
end
