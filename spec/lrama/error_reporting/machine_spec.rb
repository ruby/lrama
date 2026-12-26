# frozen_string_literal: true

require "lrama/error_reporting/machine"
require "lrama/error_reporting/syntax/parser"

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

  it "keeps the deepest capture for a longest repetition and backs off to complete the pattern" do
    expr = [:seq, [:capture, "opening", [:symbol, "'('"]], [:longest_star, [:any]]]
    m, p = compile(expr)
    expect(m.match(p, walk("list", "'('", "'('", "NUM"), 0)).to eq([[2, 2]])
  end

  it "chooses the same capture regardless of how alternatives before a longest match are grouped" do
    stack = walk("list", "'('", "'('", "'('", "NUM")
    ["('(' | NUM) | NUM; NUM", "'(' | (NUM | NUM; NUM)"].each do |choice|
      source = "rule d = parse error | x='('; (#{choice}); _** {}"
      spec = Lrama::ErrorReporting::Syntax::Parser.parse(source, path)
      machine = described_class.new(view, spec, path)
      expect(machine.match(machine.patterns.first.first.first, stack, 0)).to eq([[4, 4]])
    end
  end

  it "shares equivalent paths through repeated optional symbols before a longest match" do
    optional = [:optional, [:symbol, "NUM"]]
    sequence = Array.new(8, optional).reduce { |left, right| [:seq, left, right] }
    prefix = [:seq, [:capture, "base", [:any]], sequence]
    machine, pattern = compile([:seq, prefix, [:longest_star, [:any]]])
    expect(pattern.variants.size).to eq(2)
    expect(machine.match(pattern, walk("list", "NUM"), 0)).to eq([[1, 1]])
  end

  context "with distinct optional symbols next to a longest repetition" do
    let(:names) { Array.new(12) { |i| "T#{i}" } }
    let(:grammar) do
      pipeline.build_grammar("%token #{names.join(' ')}\n%%\ns: #{names.join(' ')};", "sequence.y")
    end
    let(:sequence) do
      names.map { |name| [:optional, [:symbol, name]] }.reduce { |left, right| [:seq, left, right] }
    end

    it "uses one matcher when only success or failure is observable" do
      prefix = [:seq, [:symbol, names.first], sequence]
      machine, pattern = compile([:seq, prefix, [:longest_star, [:any]]])
      expect(pattern.variants&.size).to be_nil
      expect(machine.match(pattern, walk(*names), 0)).to eq([])
      expect(machine.match(pattern, [0], 0)).to be_nil
    end

    it "shares an action across guarded patterns without expanding capture-free choices" do
      options = names.map { |name| "#{name}?" }.join("; ")
      source = "rule d = parse error\n| #{options}; _** @ YYEOF\n| T1 @ T0 {}"
      spec = Lrama::ErrorReporting::Syntax::Parser.parse(source, path)
      machine = described_class.new(view, spec, path)
      patterns = machine.patterns.first.first
      expect(patterns.first.variants&.size).to be_nil
      expect(machine.match_clause(patterns, walk(*names), view.terminal_number("YYEOF"))).not_to be_nil
      expect(machine.match_clause(patterns, walk("T0", "T1"), view.terminal_number("T0"))).not_to be_nil
      expect(machine.match_clause(patterns, walk("T0"), view.terminal_number("T0"))).to be_nil
    end

    it "preserves captures while skipping symbol pairs that cannot be adjacent on the stack" do
      prefix = [:seq, [:capture, "base", [:any]], sequence]
      machine, pattern = compile([:seq, prefix, [:longest_star, [:any]]])
      expect(pattern.variants.size).to be <= 1 + names.size * (names.size + 1) / 2
      expect(machine.match(pattern, walk(*names), 0)).to eq([[11, 11]])
    end
  end

  context "when every pair of symbols is possible but no triple is" do
    let(:names) { Array.new(8) { |i| "T#{i}" } }
    let(:pairs) { names.combination(2).to_a }
    let(:grammar) do
      branches = pairs.map { |a, b| "X #{a} #{b} END" }
      pipeline.build_grammar("%token X END #{names.join(' ')}\n%%\ns: #{branches.join(' | ')};", "pairs.y")
    end

    it "only builds matchers for paths through the LR states" do
      options = names.map { |name| "#{name}?" }.join("; ")
      source = "rule d = parse error | base=X; #{options}; END** {}"
      spec = Lrama::ErrorReporting::Syntax::Parser.parse(source, path)
      machine = described_class.new(view, spec, path)
      pattern = machine.patterns.first.first.first
      expect(pattern.variants.size).to be <= 1 + names.size + pairs.size
      pairs.each do |a, b|
        expect(machine.match(pattern, walk("X", a, b), 0)).to eq([[1, 1]])
      end
    end
  end

  context "when more than 256 capture paths are possible" do
    let(:names) { Array.new(9) { |i| "T#{i}" } }
    let(:grammar) do
      branches = names.map { |name| "#{name} s" }
      pipeline.build_grammar("%token #{names.join(' ')}\n%%\ns: %empty | #{branches.join(' | ')};", "recursive.y")
    end

    it "keeps the shortest successful alternative" do
      options = names.map { |name| "#{name}?" }.join("; ")
      spec = Lrama::ErrorReporting::Syntax::Parser.parse("rule d = parse error | base=_; #{options}; _** {}", path)
      machine = described_class.new(view, spec, path)
      pattern = machine.patterns.first.first.first
      expect(machine.match(pattern, walk(*names), 0)).to eq([[8, 8]])
    end
  end

  context "with choices above a longest repetition" do
    let(:grammar) { pipeline.build_grammar("%token A B\n%%\ns: %empty | A s | B s;", "choices.y") }

    def compile_choices(expression)
      spec = Lrama::ErrorReporting::Syntax::Parser.parse("rule d = parse error | #{expression} {}", path)
      machine = described_class.new(view, spec, path)
      [machine, machine.patterns.first.first.first]
    end

    it "shares a matcher for choices at fixed depths from the stack top" do
      choices = Array.new(12, "(A | B)").join("; ")
      machine, pattern = compile_choices("x=_; _**; #{choices}")
      expect(pattern.variants&.size).to be_nil
      expect(machine.match(pattern, walk(*(%w[A B] * 7)), 0)).to eq([[1, 1]])
      expect(machine.match(pattern, walk(*(%w[A B] * 6)), 0)).to be_nil
    end

    it "keeps source order when a trailing repetition can move the choice" do
      machine, pattern = compile_choices("_**; x=_; (A | B); _*")
      expect(machine.match(pattern, walk("B", "A", "B"), 0)).to eq([[1, 1]])
    end

    it "keeps source order when the final alternatives have different widths" do
      machine, pattern = compile_choices("_**; (x=A | x=B); (A; B | B)")
      expect(machine.match(pattern, walk("B", "A", "B"), 0)).to eq([[2, 2]])
    end
  end

  it "compares the lengths of different ways to match a repeated operand" do
    operand = [:alt, [:symbol, "NUM"], [:seq, [:symbol, "'('"], [:symbol, "NUM"]]]
    expr = [:seq, [:capture, "before", [:any]], [:longest_star, operand]]
    m, p = compile(expr)
    expect(m.match(p, walk("list", "'('", "NUM"), 0)).to eq([[1, 1]])
  end

  it "keeps the shortest ordinary choice when an unrelated longest branch cannot match" do
    short = [:capture, "x", [:symbol, "NUM"]]
    long = [:seq, [:capture, "x", [:symbol, "'('"]], [:symbol, "NUM"]]
    unreachable = [:seq, [:capture, "x", [:symbol, "'+'"]], [:longest_star, [:symbol, "'+'"]]]
    m, p = compile([:alt, [:alt, long, short], unreachable])
    expect(m.match(p, walk("list", "'('", "NUM"), 0)).to eq([[3, 3]])
  end

  it "retains captures inside the longest path through an ambiguous repeated operand" do
    operand = [:alt, [:symbol, "NUM"], [:seq, [:symbol, "'('"], [:capture, "x", [:symbol, "NUM"]]]]
    expr = [:seq, [:capture, "before", [:any]], [:longest_star, operand]]
    m, p = compile(expr)
    snapshot = m.match(p, walk("list", "'('", "NUM"), 0)
    expect(snapshot.fetch(p.captures.fetch("x"))).to eq([3, 3])
    expect(snapshot.fetch(p.captures.fetch("before"))).to eq([1, 1])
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
    g = pipeline.build_grammar("%%\nstart: separated_nonempty_list(',', 'x');", "list.y")
    s = pipeline.compute_states(g)
    v = Lrama::ErrorReporting::GrammarView.new(g, s, Lrama::Context.new(s))
    expect(v.symbol_number("separated_nonempty_list(',', 'x')")).to eq(g.rules.last.rhs.first.number)
  end

  # Try one hypothetical terminal at a time and run the actual parser table.
  def reduction_spans(parser, stack, terminal, wanted)
    states = stack.dup
    base = states.size - 1
    spans = []
    while (action = parser.action(states.last, terminal)) < -1
      rule = parser.rule(-action)
      states.pop(rule.rhs.size)
      base = [base, states.size - 1].min
      lhs = rule.lhs.number
      states << parser.goto(states.last, lhs)
      spans << [base + 1, stack.size - 1] if lhs == wanted && states.size == base + 2
    end
    spans
  end

  it "accepts the shortest actual reduction chain for a single hypothetical lookahead" do
    m, p = compile([:capture, "x", [:reduce, [:symbol, "expr"]]])
    longest, lp = compile([:capture, "x", [:longest_reduce, [:symbol, "expr"]]])
    simulator = view.simulator
    tokens = ["'('", "NUM", "'+'", "'*'", "')'", "LF"].map { |s| view.terminal_number(s) }
    wanted = view.symbol_number("expr")
    stacks = {}
    tokens.repeated_permutation(4) do |input|
      result = simulator.parse(input)
      stacks[result.stack] = true unless result.accepted?
    end
    stacks.each_key do |stack|
      spans = (0...view.term_count).flat_map { |t| reduction_spans(simulator.parser, stack, t, wanted) }
      expected = spans.max_by(&:first)
      expect(m.match(p, stack, 0)).to eq(expected && [expected]), "stack #{stack.inspect}"
      widest = spans.min_by(&:first)
      expect(longest.match(lp, stack, 0)).to eq(widest && [widest]), "stack #{stack.inspect}"
    end
  end

  context "when different lookaheads reduce different numbers of frames" do
    let(:grammar) do
      pipeline.build_grammar(<<~GRAMMAR, "lookaheads.y")
        %token P Q A B
        %%
        start: prefix value A | value B;
        prefix: P;
        value: short | long;
        short: Q;
        long: prefix Q;
      GRAMMAR
    end

    it "chooses the longest reduction across all lookaheads and backs off for a required suffix" do
      longest = [:capture, "x", [:longest_reduce, [:symbol, "value"]]]
      stack = walk("prefix", "Q")
      m, p = compile(longest)
      expect(m.match(p, stack, 0)).to eq([[1, 2]])
      m, p = compile([:seq, [:symbol, "prefix"], longest])
      expect(m.match(p, stack, 0)).to eq([[2, 2]])
    end
  end

  context "when a lookahead reduces empty rules without end" do
    let(:grammar) do
      pipeline.build_grammar(<<~GRAMMAR, "endless.y")
        %token X Y
        %start s
        %%
        a: %empty;
        b: %empty;
        s: l X;
        l: a b l Y | %empty;
      GRAMMAR
    end

    it "matches every stack that the reductions can build" do
      { %w[a] => true, %w[a b] => true, %w[a b a b a b a] => true, %w[b a] => false, %w[a b b] => false }.each do |names, matched|
        expr = names.map { |name| [:symbol, name] }.reduce { |left, right| [:seq, left, right] }
        m, p = compile([:reduce, expr])
        expect(m.match(p, [0], 0)).to eq(matched ? [] : nil)
      end
    end
  end

  context "when precedence removes a transition and the state it led to" do
    let(:grammar) do
      pipeline.build_grammar(<<~GRAMMAR, "removed.y")
        %token A B
        %left A
        %nonassoc B
        %%
        s: p | p A | %empty | A;
        p: p A p | %empty;
      GRAMMAR
    end

    it "skips alternatives that need the removed transition" do
      choice = [:alt, [:star, [:symbol, "p"]], [:seq, [:seq, [:symbol, "p"], [:symbol, "A"]], [:symbol, "A"]]]
      m, p = compile([:seq, [:seq, [:capture, "x", [:any]], [:optional, choice]], [:longest_star, [:any]]])
      expect(m.match(p, walk("p", "A"), 0)).to eq([[1, 1]])
    end
  end

  context "when a reduction can start at any depth" do
    let(:grammar) do
      pipeline.build_grammar(<<~GRAMMAR, "statements.y")
        %token N
        %%
        lines: line | lines ';' line;
        line: expr | '{' lines '}' | expr '=' expr;
        expr: term | expr '+' term | expr '-' term;
        term: factor | term '*' factor | term '/' factor;
        factor: N | '(' args ')' | N '(' args ')' | '[' args ']';
        args: expr | args ',' expr;
      GRAMMAR
    end

    it "only builds rows for stacks that the parser can reach" do
      expr = [:seq, [:seq, [:symbol, "'('"], [:reduce, [:symbol, "expr"]]], [:star, [:any]]]
      m, p = compile(expr)
      expect(p.dfa.rows.size).to be < states.states.size
      expect(m.match(p, walk("'('", "N", "'('", "N"), 0)).to eq([])
      expect(m.match(p, walk("'['", "N"), 0)).to be_nil
    end
  end

  it "names the spec line and suggests close grammar symbols" do
    expect { compile([:symbol, "NUN"]) }.to raise_error(Lrama::ErrorReporting::Error, /grammar\.errors:7:.*NUN.*NUM/)
  end
end
