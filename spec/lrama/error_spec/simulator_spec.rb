# frozen_string_literal: true

require "lrama/error_spec/simulator"

RSpec.describe Lrama::ErrorSpec::Simulator do
  let(:pipeline) { Lrama::Pipeline.new }
  let(:grammar) do
    pipeline.build_grammar("%token A B C\n%%\nstart: chain B; chain: tail; tail: A;", "chain.y")
  end
  let(:context) { Lrama::Context.new(pipeline.compute_states(grammar)) }
  let(:simulator) { described_class.new(context) }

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

  it "accepts the complete input" do
    expect(simulator.parse([3, 4])).to be_accepted
  end
end
