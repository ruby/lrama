# frozen_string_literal: true

require "lrama/error_reporting/coverage"
require "lrama/error_reporting/machine"
require "lrama/error_reporting/syntax/parser"

RSpec.describe "Reachable parser diagnostics" do
  let(:pipeline) { Lrama::Pipeline.new }
  let(:grammar) do
    pipeline.build_grammar("%token L R X Y A BAD\n%%\nstart: L body R | X body Y; body: %empty | A body;", "list.y")
  end
  let(:states) { pipeline.compute_states(grammar) }
  let(:context) { Lrama::Context.new(states) }
  let(:view) { Lrama::ErrorReporting::GrammarView.new(grammar, states, context) }
  let(:simulator) { view.simulator }
  let(:coverage) { Lrama::ErrorReporting::Coverage.new(view) }

  def analyze(clauses)
    spec = Lrama::ErrorReporting::Syntax::Parser.parse("rule d = parse error\n" + clauses, "list.errors")
    machine = Lrama::ErrorReporting::Machine.new(view, spec, "list.errors")
    coverage.analyze(spec, machine, timeout: 10)
  end

  def compile_suggestion(gap)
    spec = Lrama::ErrorReporting::Syntax::Parser.parse("rule d = parse error | #{gap.pattern} {}", "list.errors")
    Lrama::ErrorReporting::Machine.new(view, spec, "list.errors")
  end

  it "reports exactly the reachable state/token pairs, with shortest replayable sentences" do
    report = coverage.analyze(timeout: 10)
    expect(report.complete).to be(true)
    observed = {}
    tokens = %w[L R X Y A BAD YYUNDEF YYEOF].map { |name| view.terminal_number(name) }
    (0..4).each do |length|
      tokens.repeated_permutation(length) do |words|
        result = simulator.parse(words)
        next if result.accepted?
        pair = [result.stack.last, view.symbol_name(result.lookahead)]
        observed[pair] ||= result.position
      end
    end
    expect(report.uncovered.map { |gap| [gap.state, gap.lookahead] }).to match_array(observed.keys)
    report.uncovered.each do |gap|
      result = simulator.parse(gap.sentence.map { |t| view.terminal_number(t) })
      expect([result.stack, view.symbol_name(result.lookahead)]).to eq([gap.stack, gap.lookahead])
      expect(result.position).to eq(observed.fetch([gap.state, gap.lookahead]))
    end
  end

  it "distinguishes stacks below the same top and records a gap conditional on a partial action" do
    report = analyze("| L; A* @ BAD {}\n| X; A* @ BAD %partial { YYSYNTAX_DIAGNOSTIC_REJECT; }")
    gap = report.uncovered.find { |g| g.lookahead == "BAD" && g.stack.last == view.symbol_states(view.symbol_number("A")).first }
    expect(gap.conditional).to be(true)
    expect(gap.sentence).to eq(%w[X A BAD])
    expect(gap.pattern).to include("BAD")
  end

  it "identifies precisely which earlier total clauses shadow a later one" do
    report = analyze("| L; A* @ BAD {}\n| X; A* @ BAD {}\n| A @ BAD {}\n| A @ R {}\n| L @ A {}")
    redundant = report.redundant.map { |r| [r.clause, r.covered_by] }
    expect(redundant).to eq([[3, [1, 2]], [5, []]])
  end

  it "proves coverage on an infinitely recursive grammar and never proves redundancy after a timeout" do
    expect(analyze("| {}").uncovered).to be_empty
    report = coverage.analyze(timeout: 0)
    expect(report.complete).to be(false)
    expect(report.redundant).to be_empty
  end

  context "when a shared reduction is followed by different shifts" do
    let(:grammar) { pipeline.build_grammar("%token X Y A B\n%%\ns: p A | p B | Y p A; p: q; q: X;", "shared.y") }

    it "keeps each pending token through the chain of reductions" do
      report = coverage.analyze
      expect(report.complete).to be(true)
      sentences = report.uncovered.map(&:sentence)
      expect(sentences).to include(%w[X A A], %w[X B A], %w[Y X A A], %w[Y X B])
      expect(sentences).not_to include(%w[Y X B A])
    end
  end

  context "with a parameterized nonterminal whose expanded name contains literals" do
    let(:grammar) { pipeline.build_grammar("%token A X Y\n%%\nstart: separated_list(',', A) X Y;", "list.y") }

    it "suggests a compilable pattern that matches its witness" do
      report = coverage.analyze(timeout: 10)
      gap = report.uncovered.find { |g| g.sentence == %w[X YYEOF] }
      machine = compile_suggestion(gap)
      expect(machine.match(machine.patterns.first.first.first, gap.stack, view.terminal_number(gap.lookahead))).to eq([])
    end
  end

  context "with terminals whose names have special meanings in stack patterns" do
    let(:grammar) { pipeline.build_grammar("%token A _ .\n%%\ns: _ A | . A | A;", "punctuation.y") }

    it "compiles every suggested guard and stack pattern and matches the replayed error" do
      gaps = coverage.analyze.uncovered
      expect(gaps.map(&:sentence)).to include(%w[_ .], %w[. _])
      gaps.each do |gap|
        result = simulator.parse(gap.sentence.map { |t| view.terminal_number(t) })
        machine = compile_suggestion(gap)
        pattern = machine.patterns.first.first.first
        expect(pattern.lookahead).to eq([result.lookahead])
        expect(machine.match(pattern, result.stack, result.lookahead)).to eq([])
      end
    end
  end

  context "when the parser fails before reading a lookahead" do
    let(:grammar) { pipeline.build_grammar("%token A\n%%\ns: A dead; dead: dead;", "unproductive.y") }

    it "matches the suggestion without asking the scanner to supply YYEMPTY" do
      gap = coverage.analyze.uncovered.fetch(0)
      expect([gap.sentence, gap.lookahead]).to eq([[], "YYEMPTY"])
      machine = compile_suggestion(gap)
      result = simulator.parse([])
      expect(machine.match(machine.patterns.first.first.first, result.stack, result.lookahead)).to eq([])
    end
  end

  context "with a cycle of nullable reductions after conflict resolution" do
    let(:grammar) { pipeline.build_grammar("%token X Y\n%%\ns: a X; a: b | Y; b: a b | %empty;", "cycle.y") }

    it "excludes divergent paths and still proves coverage for paths that report an error" do
      report = analyze("| {}")
      expect(report.complete).to be(true)
      expect(report.uncovered).to be_empty
      expect(report.redundant).to be_empty
    end
  end
end
