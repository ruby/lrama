# frozen_string_literal: true

require "lrama/error_reporting/machine"

RSpec.describe Lrama::ErrorReporting::Machine do
  let(:grammar) { pipeline.build_grammar(File.read(sample_path("calc.y")), "calc.y") }
  let(:pipeline) { Lrama::Pipeline.new }
  let(:states) { pipeline.compute_states(grammar) }
  let(:view) { Lrama::ErrorReporting::GrammarView.new(grammar, states, Lrama::Context.new(states)) }
  let(:path) { "grammar.errors" }

  def compile(expr, lookahead = [])
    pattern = Struct.new(:expr, :lookahead, :line).new(expr, lookahead, 7)
    clause = Struct.new(:patterns).new([pattern])
    rule = Struct.new(:clauses).new([clause])
    machine = described_class.new(view, Struct.new(:rules).new([rule]), path)
    [machine, machine.patterns.first.first.first]
  end

  def walk(*symbols)
    symbols.inject([0]) do |stack, symbol|
      trans = states.states.fetch(stack.last).transitions_by_symbol_number.fetch(view.symbol_number(symbol))
      stack + [trans.to_state.id]
    end
  end

  it "tests items at the last shift, follows hypothetical reductions, and preserves capture bounds" do
    expr = [:seq, [:capture, "op", [:symbol, "'+'"]],
            [:capture, "expression", [:reduce, [:seq, [:symbol, "expr"], [:filter, "expr", ["expr", "'+'", "expr", "."]]]]]]
    m, p = compile(expr, [[:token, "LF"]])
    stack = walk("list", "expr", "'+'", "NUM")
    captures = m.match(p, stack, view.terminal_number("LF"))
    expect(captures.fetch(p.captures.fetch("op"))).to eq([3, 3])
    expect(captures.fetch(p.captures.fetch("expression"))).to eq([4, 4])
    expect(m.match(p, stack, view.terminal_number("'('"))).to be_nil
  end

  it "chooses the shortest repetition that permits the suffix to match" do
    expr = [:seq, [:capture, "opening", [:symbol, "'('"]], [:star, [:any]]]
    m, p = compile(expr)
    expect(m.match(p, walk("list", "'('", "'('", "NUM"), 0)).to eq([[3, 3]])
  end

  it "matches the initial state with a zero-width filter, but never consumes the sentinel" do
    m, p = compile([:filter, "list", ["."]])
    expect(m.match(p, [0], 0)).to eq([])
    m, p = compile([:any])
    expect(m.match(p, [0], 0)).to be_nil
  end

  it "binds a shared capture across alternatives and records all possible symbols" do
    m, p = compile([:alt, [:capture, "x", [:symbol, "'('"]], [:capture, "x", [:symbol, "NUM"]]])
    expect(p.guaranteed_captures).to eq(["x"])
    expect(p.capture_symbols["x"]).to contain_exactly(view.symbol_number("'('"), view.symbol_number("NUM"))
    expect(m.match(p, walk("list", "NUM"), 0)).to eq([[2, 2]])
  end

  it "resolves parameterized symbol arguments containing literal punctuation" do
    g = pipeline.build_grammar("%%\nstart: separated_list(',', 'x');", "list.y")
    s = pipeline.compute_states(g)
    v = Lrama::ErrorReporting::GrammarView.new(g, s, Lrama::Context.new(s))
    expect(v.symbol_number("separated_list(',', 'x')")).to eq(g.rules.last.rhs.first.number)
  end

  # Try one hypothetical terminal at a time and run the actual parser table.
  def reduction_spans(parser, stack, terminal, wanted)
    states = stack.dup
    base = states.size - 1
    spans = []
    while (action = parser.action(states.last, terminal)) < -1
      rule = -action
      states.pop(parser.rhs_lengths.fetch(rule))
      base = [base, states.size - 1].min
      lhs = parser.lhs_by_rule.fetch(rule)
      states << parser.goto(states.last, lhs)
      spans << [base + 1, stack.size - 1] if lhs == wanted && states.size == base + 2
    end
    spans
  end

  it "accepts the shortest actual reduction chain for a single hypothetical lookahead" do
    m, p = compile([:capture, "x", [:reduce, [:symbol, "expr"]]])
    parser = Lrama::ErrorReporting::Simulator.new(Lrama::Context.new(states))
    tokens = ["'('", "NUM", "'+'", "'*'", "')'", "LF"].map { |s| view.terminal_number(s) }
    wanted = view.symbol_number("expr")
    stacks = {}
    tokens.repeated_permutation(4) do |input|
      result = parser.parse(input)
      stacks[result.stack] = true unless result.accepted?
    end
    stacks.each_key do |stack|
      spans = (0...view.term_count).flat_map { |t| reduction_spans(parser, stack, t, wanted) }
      expected = spans.max_by(&:first)
      expect(m.match(p, stack, 0)).to eq(expected && [expected]), "stack #{stack.inspect}"
    end
  end

  it "names the spec line and suggests close grammar symbols" do
    expect { compile([:symbol, "NUN"]) }.to raise_error(ArgumentError, /grammar\.errors:7:.*NUN.*NUM/)
  end
end
