# frozen_string_literal: true

RSpec.describe "Automaton::Normalizer" do
  def grammar_for(file)
    path = fixture_path(file)
    grammar = Lrama::Parser.new(File.read(path), path).parse
    grammar.prepare
    grammar
  end

  it "names midrule actions by the parent's normalized prefix" do
    keys = ["midrule_base", "midrule_shifted"].map do |name|
      grammar = grammar_for("automaton/#{name}.y")
      normalizer = Lrama::Automaton::Normalizer.new(grammar)
      grammar.rules.map { |rule| normalizer.rule_key(rule) }
    end
    expect(keys.first).to include("$@{stmt: A}: ε", "$@{stmt: A $@ B}: ε", "@{stmt: B}: ε")
    expect(keys.first - keys.last).to be_empty
  end

  it "refers to earlier midrule actions by their markers in a long production" do
    rhs = "'x' {} " * 12 + "'y'"
    grammar = Lrama::Pipeline.new.build_grammar("%%\nstmt: #{rhs};", "midrules.y")
    normalizer = Lrama::Automaton::Normalizer.new(grammar)
    actions = grammar.rules.select { |rule| rule.lhs.midrule? }
    expect(actions.size).to eq(12)
    expect(normalizer.symbol_key(actions.last.lhs)).to eq("$@{stmt: #{"'x' $@ " * 11}'x'}")
  end

  it "keeps midrule keys with their alternatives when a shared prefix is reordered" do
    alternatives = ["'a' {} 'b'", "'a' {} tail"]
    keys = [alternatives, alternatives.reverse].map do |order|
      grammar = Lrama::Pipeline.new.build_grammar("%%\ns: #{order.join(" | ")}; tail: 'c' | 'd';", "midrules.y")
      normalizer = Lrama::Automaton::Normalizer.new(grammar)
      grammar.rules.map { |rule| normalizer.rule_key(rule) }
    end
    expect(keys.first).to match_array(keys.last)
  end

  it "distinguishes duplicate rules and their dotted items" do
    grammar = grammar_for("ielr/duplicate_rules.y")
    normalizer = Lrama::Automaton::Normalizer.new(grammar)
    rules = grammar.rules.last(2)
    expect(rules.map { |rule| normalizer.rule_key(rule) }).to eq(["item: 'a'", "item: 'a'#2"])
    items = rules.map { |rule| Lrama::State::Item.new(rule: rule, position: 1) }
    expect(items.map { |item| normalizer.item_key(item) }).to eq(["item: 'a' •", "item: 'a' •#2"])
  end

  it "keeps original token names and places the dot after an empty production" do
    grammar = grammar_for("automaton/midrule_base.y")
    normalizer = Lrama::Automaton::Normalizer.new(grammar)
    expect(normalizer.symbol_key(grammar.eof_symbol)).to eq("YYEOF")
    item = Lrama::State::Item.new(rule: grammar.rules.find(&:empty_rule?), position: 0)
    expect(normalizer.item_key(item)).to eq("$@{stmt: A}: ε •")
  end
end
