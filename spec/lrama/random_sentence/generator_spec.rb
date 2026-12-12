# frozen_string_literal: true

require "spec_helper"

RSpec.describe Lrama::RandomSentence::Generator do
  def build(text)
    Lrama::Pipeline.new.build_grammar(text, "random_sentence.y")
  end

  def symbol(grammar, name)
    grammar.find_symbol_by_s_value!(name)
  end

  # Replays the leftmost derivation and returns the sentence it derives.
  def replay(start, rules)
    form = [start]
    rules.each do |rule|
      index = form.index(&:nterm?)
      expect(form[index]).to eq(rule.lhs)
      form[index, 1] = rule.rhs
    end
    expect(form).to all(be_term)
    form
  end

  it "computes the shortest length and the height of the shortest derivation" do
    grammar = build(<<~GRAMMAR)
      %token a b
      %%
      s: x x | a ;
      x: %empty | b x ;
    GRAMMAR
    generator = described_class.new(grammar)

    expect(generator.min_len(symbol(grammar, "s"))).to eq(0)
    expect(generator.min_height(symbol(grammar, "s"))).to eq(2)
    expect(generator.min_len(symbol(grammar, "x"))).to eq(0)
    expect(generator.min_height(symbol(grammar, "x"))).to eq(1)
    expect(generator.min_len(symbol(grammar, "a"))).to eq(1)
    expect(generator.generate(symbol(grammar, "s"), length: 0)).to eq([])
  end

  it "stops on unit rule cycles and derives sentences of the grammar" do
    grammar = build(<<~GRAMMAR)
      %token a
      %%
      s: t | s a s | a ;
      t: s ;
    GRAMMAR
    start = symbol(grammar, "s")

    expect(described_class.new(grammar).derive(start, length: 0).rules.map(&:lhs)).to eq([start])
    10.times do |seed|
      derivation = described_class.new(grammar, random: Random.new(seed)).derive(start, length: 15)
      expect(replay(start, derivation.rules)).to eq(derivation.tokens)
    end
  end

  it "bounds unit cycles even when the token budget never decreases" do
    rules = 10.times.map { |i| "x#{i}: x#{i + 1} | x0 ;" }
    grammar = build("%%\n#{rules.join("\n")}\nx10: 'a' ;")
    start = symbol(grammar, "x0")
    generator = described_class.new(grammar, random: Random.new(0))

    derivation = generator.derive(start, length: 2)
    expect(derivation.rules.size).to be <= 2 * generator.min_height(start)
    expect(derivation.tokens.map(&:name)).to eq(["'a'"])
  end

  it "keeps the target length unless the shortest sentence is longer" do
    grammar = build(<<~GRAMMAR)
      %token a b
      %%
      s: s a | b b b ;
    GRAMMAR
    start = symbol(grammar, "s")
    lengths = Array.new(50) { |seed| described_class.new(grammar, random: Random.new(seed)).generate(start, length: 6).size }

    expect(lengths).to all(be_between(3, 6))
    expect(lengths.max).to be > 3
    expect(described_class.new(grammar).generate(start, length: 1).map(&:name)).to eq(%w[b b b])
  end

  it "generates the same tokens with and without a derivation history" do
    grammar = build("%%\ns: 'x' s | %empty ;")
    start = symbol(grammar, "s")
    plain = described_class.new(grammar, random: Random.new(42))
    recorded = described_class.new(grammar, random: Random.new(42))

    10.times do
      expect(plain.generate(start, length: 10)).to eq(recorded.derive(start, length: 10).tokens)
    end
  end

  it "reproduces the same sentences from the same seed" do
    grammar = Lrama::Pipeline.new.build_grammar(File.read(sample_path("calc.y")), "calc.y")
    start = symbol(grammar, "list")
    sentences = Array.new(2) do
      generator = described_class.new(grammar, random: Random.new(42))
      Array.new(10) { generator.generate(start, length: 15).map(&:name) }
    end

    expect(sentences.first).to eq(sentences.last)
    expect(sentences.first.uniq.size).to be > 1
  end

  it "ignores rules with error and nonterminals without other rules" do
    grammar = build(<<~GRAMMAR)
      %token a b
      %%
      s: error | a s | b | u ;
      u: error | u a ;
    GRAMMAR
    generator = described_class.new(grammar)

    expect(generator.generatable?(symbol(grammar, "u"))).to be(false)
    expect(generator.terminals(symbol(grammar, "s")).map(&:name)).to contain_exactly("a", "b")
    expect { generator.generate(symbol(grammar, "u"), length: 5) }.to raise_error(ArgumentError, /u derives no sentence/)
    20.times do
      expect(generator.generate(symbol(grammar, "s"), length: 8).map(&:name)).to satisfy { |names| names.last == "b" && (names - %w[a b]).empty? }
    end
  end
end
