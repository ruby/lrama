# frozen_string_literal: true

require "spec_helper"

RSpec.describe Lrama::RandomSentence::Concretizer do
  let(:grammar) do
    Lrama::Pipeline.new.build_grammar(<<~'GRAMMAR', "concrete.y")
      %token NUM tEQ "==" tQUOTE "\"\\" LF
      %%
      s: NUM tEQ NUM '\n' tQUOTE LF ;
    GRAMMAR
  end
  let(:symbols) { grammar.rules.find { |rule| rule.lhs.name == "s" }.rhs }

  it "spells tokens from the map first, then string aliases and characters" do
    concretizer = described_class.new({ "NUM" => ["1"], "tEQ" => "=", "LF" => "\n" }, random: Random.new(1))

    expect(concretizer.unspellable(symbols)).to be_empty
    expect(concretizer.concretize(symbols)).to eq("1 = 1 \n\"\\ \n")
  end

  it "lists tokens without spellings" do
    concretizer = described_class.new({}, random: Random.new(1))

    expect(concretizer.unspellable(symbols).map(&:name)).to eq(%w[NUM NUM LF])
  end

  it "rejects map values that are not strings" do
    expect { described_class.new({ "NUM" => 1 }, random: Random.new) }.to raise_error(ArgumentError, /NUM/)
    expect { described_class.new({ "NUM" => [] }, random: Random.new) }.to raise_error(ArgumentError, /NUM/)
  end
end
