# frozen_string_literal: true

require "timeout"
require "lrama/error_reporting/simulator"

RSpec.describe Lrama::ErrorReporting::Simulator do
  let(:pipeline) { Lrama::Pipeline.new }
  let(:grammar) do
    pipeline.build_grammar("%token A B C\n%%\nstart: chain B; chain: tail; tail: A;", "chain.y")
  end
  let(:context) { Lrama::Context.new(pipeline.compute_states(grammar)) }
  let(:simulator) { described_class.new(context, grammar) }

  it "keeps the stack from the last shift across successive default reductions" do
    result = simulator.parse([3, 5])
    expect(result).not_to be_accepted
    expect(result.stack.map { |state| context.yystos.fetch(state) }).to eq([0, 3])
    expect([result.position, result.lookahead]).to eq([1, 5])
  end

  it "reports end of input when the grammar expects another token" do
    result = simulator.parse([3])
    expect([result.position, result.lookahead]).to eq([1, 0])
  end

  it "stops a cycle of reductions without consuming another token" do
    cycle = pipeline.build_grammar("%start s\n%%\nx: x | 'a'; s: x;", "cycle.y")
    parser = described_class.new(Lrama::Context.new(pipeline.compute_states(cycle)), cycle)
    expect do
      Timeout.timeout(2) { parser.parse([3]) }
    end.to raise_error(ArgumentError, /no progress at token 2/)
  end

  it "stops repeated shifts of implicit EOF" do
    cycle = pipeline.build_grammar("%token X\n%%\ns: YYEOF s | X;", "eof.y")
    parser = described_class.new(Lrama::Context.new(pipeline.compute_states(cycle)), cycle)
    expect do
      Timeout.timeout(1) { parser.parse([]) }
    end.to raise_error(ArgumentError, /no progress at token 1/)
  end

  it "undoes empty and multi-symbol reductions only since the last shift" do
    g = pipeline.build_grammar("%token A B C\n%%\nstart: pair B; pair: A A tail; tail: %empty;", "pair.y")
    ctx = Lrama::Context.new(pipeline.compute_states(g))
    result = described_class.new(ctx, g).parse([3, 3, 5])
    expect(result.stack.map { |state| ctx.yystos.fetch(state) }).to eq([0, 3, 3])
    expect([result.position, result.lookahead]).to eq([2, 5])
  end

  it "accepts the complete input" do
    expect(simulator.parse([3, 4])).to be_accepted
  end
end
