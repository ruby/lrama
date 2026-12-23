# frozen_string_literal: true

require_relative "lib/inputs"
require_relative "lib/shrinker"
require_relative "lib/verdict"
require_relative "worker"

RSpec.describe IELRVerify do
  def read(text)
    IELRVerify::GrammarReader.read(text)
  end

  # Parsers of lrama for { name => [text, type] }
  def generate(grammars)
    inputs = grammars.map { |name, (text, type)| IELRVerify::Inputs.prepare(IELRVerify::Input.new(name, nil, nil, text), type) }
    Dir.mktmpdir("ielr-verify-spec-") do |directory|
      paths = inputs.map { |input| File.join(directory, input.name) }
      IELRVerify::Inputs.write(inputs, paths)
      results = IELRWorker.generate(IELRVerify::Inputs::ROOT, paths, timeout: 30).values
      inputs.zip(results).map { |input, artifacts| [input.name, [input.grammar, artifacts.fetch("parser.c")]] }.to_h
    end
  end

  def corpus(name)
    File.read(File.join(IELRVerify::Inputs::CORPUS, "#{name}.y"))
  end

  def parser(text, type)
    generate("grammar" => [text, type]).fetch("grammar")
  end

  # Replaces one number of an array in the C source.
  def rewrite(source, array, index)
    source.sub(/^(static const \w+ #{array}\[\] =\s*\{)(.*?)(\};)/m) do
      head, body, tail = $1, $2, $3
      numbers = body.scan(/-?\d+/).map(&:to_i)
      numbers[index] = yield(numbers[index])
      head + numbers.join(", ") + tail
    end
  end

  describe IELRVerify::GrammarReader do
    it "reads precedence, %prec, midrule actions and aliases" do
      grammar = read(<<~Y)
        %token NUM "number" END_ 0
        %left '+'
        %right '*'
        %nonassoc '<'
        %precedence NEG
        %%
        e: e '+' e { $$ = '}'; } | '-' e %prec NEG | "number" | '(' { "{"; } e ')' ;
      Y

      expect(grammar.precedence).to eq("'+'" => [1, :left], "'*'" => [2, :right], "'<'" => [3, :nonassoc], "NEG" => [4, :precedence])
      expect(grammar.rules.map { |r| [r.lhs, r.rhs, r.prec] }).to eq([
        ["$accept", ["e", "$end"], nil],
        ["e", ["e", "'+'", "e"], "'+'"],
        ["e", ["'-'", "e"], "NEG"],
        ["e", ["NUM"], "NUM"],
        ["$@1", [], nil],
        ["e", ["'('", "$@1", "e", "')'"], "')'"],
      ])
      expect(grammar.aliases).to include("\"number\"" => "NUM", "END_" => "$end")
      expect(grammar.terms).not_to include("END_")
    end

    it "rejects directives which it does not know" do
      expect { read("%unknown x\n%%\na: 'x';\n") }.to raise_error(ArgumentError, /unsupported directive: %unknown/)
    end

    it "finds cycles and hidden left recursion but not usual left recursion" do
      cycle = read("%token X\n%%\na: b;\nb: a | X;\n")
      hidden = read("%token X\n%%\na: opt a X | X;\nopt: %empty;\n")
      usual = read("%token X\n%%\na: a X | X;\n")

      expect([cycle, hidden, usual].map(&:cyclic?)).to eq([true, false, false])
      expect([hidden, usual].map(&:hidden_left_recursion?)).to eq([true, false])
    end
  end

  describe IELRVerify::Reference do
    it "leaves out rules which derive no sentence" do
      grammar = read("%token X Y Z\n%%\ns: a Z | bad Y;\na: X | X bad;\nbad: Y bad;\n")
      reference = described_class.new(grammar)

      rules = reference.states.flat_map { |state| state.kernel.keys.map(&:first) }.uniq.map { |index| grammar.rules[index].key }
      expect(rules).to contain_exactly("$accept: s $end", "s: a Z", "a: X")
      expect(reference.states.flat_map { |state| state.actions.keys }).not_to include("Y")
    end

    it "gives up at the limit" do
      expect { described_class.new(read(corpus("c01_basic")), limit: 5) }.to raise_error(described_class::TooLarge)
    end
  end

  describe IELRVerify::CTables do
    let(:grammar) { read(corpus("c01_basic")) }

    it "reads goto tables per symbol and per rule" do
      old = described_class.new(File.read(fixture_path("ielr/goto_per_symbol.c")), grammar)
      new = described_class.new(parser(corpus("c01_basic"), "lalr")[1], grammar)

      expect(old.goto(0, 1)).not_to be_nil
      expect(IELRVerify::Isomorphism.new(grammar, old, new)).to be_same
    end

    it "rejects copies for default reductions which differ from the rule" do
      grammar, source = parser(corpus("c01_basic"), "ielr")
      state = source[/yydefact\[\] =\s*\{(.*?)\};/m, 1].scan(/\d+/).index { |rule| rule != "0" }

      %w[yydlen yydbase yydgoto].each do |array|
        expect { described_class.new(rewrite(source, array, state) { |n| n + 1 }, grammar) }.to raise_error(described_class::Broken, /yydlen, yydbase or yydgoto/)
      end
    end

    it "rejects arrays of a wrong size and rules which are not in the grammar" do
      grammar, source = parser(corpus("c01_basic"), "ielr")

      expect { described_class.new(source.sub(/(yystos\[\] =\s*\{)\s*\d+,/m) { $1 }, grammar) }.to raise_error(described_class::Broken, /yystos has/)
      expect { described_class.new(rewrite(source, "yyr2", 2) { |n| n + 1 }, grammar) }.to raise_error(described_class::Broken, /rule 2/)
    end

    it "does not take 0 in yytable for an error, because the skeleton reduces by rule 0" do
      grammar, source = parser("%nonassoc X\n%token Y\n%%\ns: e;\ne: e X e | Y;\n", "ielr")
      error = source[/^#define YYTABLE_NINF \((-\d+)\)/, 1]
      index = source[/yytable\[\] =\s*\{(.*?)\};/m, 1].scan(/-?\d+/).index(error)
      actions = [source, rewrite(source, "yytable", index) { 0 }].map do |text|
        tables = described_class.new(text, grammar)
        (0...tables.state_count).map { |state| tables.action(state, "X") }
      end

      expect(actions[0]).to include([:error, :explicit])
      expect(actions[1]).to eq(actions[0].map { |action| action == [:error, :explicit] ? [:broken] : action })
    end
  end

  describe IELRVerify::ProductCheck do
    def machine(actions, gotos, accessing, final)
      Struct.new(:actions, :gotos, :symbols, :final) do
        def action(state, term)
          actions[state].fetch(term, [:error])
        end

        def goto(state, rule)
          gotos[[state, rule]]
        end

        def accessing(state)
          symbols[state]
        end
      end.new(actions, gotos, accessing, final)
    end

    # States of the parser: 0 start, 1 after s, 2 after X, 3 after s $end, 4 after X X
    def check(changes = {}, final: 3)
      grammar = read("%nonassoc X\n%token Y\n%%\ns: X | X X %prec X;\n")
      actions = [
        { "X" => [:shift, 2] },
        { "$end" => [:shift, 3] },
        { "$end" => [:reduce, 1], "X" => [:shift, 4] },
        {},
        { "$end" => [:reduce, 2] },
      ]
      changes.each { |(state, term), action| actions[state] = actions[state].merge(term => action) }
      described_class.new(IELRVerify::Reference.new(grammar), machine(actions, { [0, 1] => 1, [0, 2] => 1 }, [nil, "s", "X", "$end", "X"], final))
    end

    it "requires a shift where canonical LR(1) shifts" do
      expect(check).to be_equivalent
      expect(check({ [0, "X"] => [:error] }).violations.map { |v| [v.path, v.term, v.actual] }).to eq([[[], "X", [:error]]])
    end

    it "requires the same reduction where canonical LR(1) reduces" do
      expect(check({ [4, "$end"] => [:reduce, 1] })).not_to be_equivalent
      expect(check({ [2, "$end"] => [:error] })).not_to be_equivalent
    end

    it "allows only complete rules where canonical LR(1) has no action" do
      expect(check({ [2, "Y"] => [:reduce, 1] })).to be_equivalent
      expect(check({ [2, "Y"] => [:reduce, 2] })).not_to be_equivalent
      expect(check({ [2, "Y"] => [:shift, 2] })).not_to be_equivalent
    end

    it "allows no reduction where %nonassoc makes an error" do
      grammar = read("%nonassoc X\n%token Y\n%%\ns: e;\ne: e X e | Y;\n")
      reference = IELRVerify::Reference.new(grammar)
      state = reference.states.find { |s| s.actions["X"] == [:error] }
      expect(state).not_to be_nil

      correct = IELRVerify::ReferenceMachine.new(reference)
      accessing = reference.states.flat_map { |s| s.transitions.map { |symbol, id| [id, symbol] } }.to_h
      correct.define_singleton_method(:accessing) { |id| accessing[id] }
      expect(described_class.new(reference, correct)).to be_equivalent
      wrong = correct.clone
      wrong.define_singleton_method(:action) { |id, term| id == state.id && term == "X" ? [:reduce, 2] : super(id, term) }
      expect(described_class.new(reference, wrong).violations.map { |v| [v.term, v.expected] }).to eq([["X", [:error]]])
    end

    it "requires that only the end of the input leads to the final state" do
      [0, 1, 2, 4].each { |state| expect(check(final: state)).not_to be_equivalent }
    end
  end

  describe IELRVerify::Isomorphism do
    let(:generated) { parser(corpus("c03_nullable_tail"), "ielr") }
    let(:grammar) { generated[0] }
    let(:tables) { IELRVerify::CTables.new(generated[1], grammar) }

    # The same parser with changed numbers of states or changed results.
    def view(tables, numbers = nil, action: nil, goto: nil, final: nil)
      numbers ||= (0...tables.state_count).to_a
      original = numbers.each_with_index.map { |to, from| [to, from] }.to_h
      Object.new.tap do |machine|
        machine.define_singleton_method(:final) { final || numbers[tables.final] }
        machine.define_singleton_method(:action) do |state, term|
          kind, argument = tables.action(original.fetch(state), term)
          result = kind == :shift ? [:shift, numbers[argument]] : [kind, argument].compact
          action ? action.call(state, term, result) : result
        end
        machine.define_singleton_method(:goto) do |state, rule|
          to = tables.goto(original.fetch(state), rule)
          to = to && numbers[to]
          goto ? goto.call(state, rule, to) : to
        end
      end
    end

    it "ignores the numbers of states" do
      numbers = [0, *(1...tables.state_count).to_a.reverse]
      renumbered = described_class.new(grammar, tables, view(tables, numbers))

      expect(renumbered).to be_same
      expect(renumbered).to be_renumbered
      expect(described_class.new(grammar, tables, view(tables))).not_to be_renumbered
    end

    it "finds a changed reduction, a changed goto of a later rule and a changed final state" do
      state, term = (0...tables.state_count).to_a.product(grammar.terms).find { |s, t| tables.action(s, t)[0] == :reduce }
      reduction = view(tables, action: ->(s, t, result) { [s, t] == [state, term] ? [:reduce, 1] : result })
      expect(described_class.new(grammar, tables, reduction).difference.symbol).to eq(term)

      # The first and the second rule of the same nonterminal have the same goto.
      first = grammar.rules.find { |r| r.lhs == "o1" && r.rhs.empty? }
      second = grammar.rules.find { |r| r.lhs == "o1" && !r.rhs.empty? }
      from = (0...tables.state_count).find { |s| tables.action(s, "'d'") == [:reduce, first.index] }
      wrong = view(tables, goto: ->(s, r, to) { [s, r] == [from, second.index] ? 1 : to })
      expect(described_class.new(grammar, tables, wrong)).not_to be_same

      expect(described_class.new(grammar, tables, view(tables, final: 1))).not_to be_same
    end

    it "finds a difference behind states which only a later reduction exposes" do
      results = generate("lalr" => [File.read(fixture_path("ielr/random_12904.y")), "lalr"], "ielr" => [File.read(fixture_path("ielr/random_12904.y")), "ielr"])
      grammar = results["ielr"][0]
      lalr, ielr = %w[lalr ielr].map { |type| IELRVerify::CTables.new(results[type][1], grammar) }

      expect(described_class.new(grammar, lalr, ielr)).not_to be_same
    end
  end

  describe IELRVerify::Witness do
    it "finds a sentence which is longer than what the enumeration tries" do
      grammar, source = parser(corpus("c16_merged_lookaheads"), "lalr")
      reference = IELRVerify::Reference.new(grammar)
      tables = IELRVerify::CTables.new(source, grammar)
      witness = described_class.find(reference, tables, IELRVerify::ProductCheck.new(reference, tables).violations)

      expect(witness.size).to be >= 9
      results = [IELRVerify::ReferenceMachine.new(reference), tables].map { |machine| IELRVerify::Simulator.new(machine, grammar).parse(witness) }
      expect(IELRVerify::Simulator.same?(*results)).to be(false)
    end
  end

  describe IELRVerify::RandomGrammar do
    it "reproduces a grammar from its seed without cycles or hidden left recursion" do
      texts = 20.times.map { |seed| described_class.generate(seed) }

      expect(described_class.generate(7)).to eq(texts[7])
      expect(texts.uniq.size).to eq(20)
      grammars = texts.map { |text| read(text) }
      expect(grammars.none? { |grammar| grammar.cyclic? || grammar.hidden_left_recursion? }).to be(true)
    end
  end

  describe IELRVerify::Shrinker do
    it "keeps only what the property needs" do
      text = "%token A B C\n%left A\n%%\ns: x B | C;\nx: A { } A | B %prec C;\n"
      shrunk = described_class.shrink(text) { |texts| texts.index { |t| read(t).rules.any? { |r| r.rhs.count("A") == 2 } } }

      expect(read(shrunk).rules.map(&:key)).to eq(["$accept: x $end", "x: A A"])
    end
  end

  describe IELRVerify::Inputs do
    it "sets the type in place and expands what only Lrama can read" do
      text = "%{\n%}\n%define lr.type lalr\n%token A\n%%\ns: option(A);\n"
      input = described_class.prepare(IELRVerify::Input.new("option", nil, nil, text), "ielr")

      expect(described_class.with_type(text, "ielr").lines[2]).to eq("%define lr.type ielr\n")
      expect(input.text.scan(/^%define.*/)).to eq(["%define lr.type ielr"])
      expect(input.grammar.rules.map(&:key)).to include("option_A: %empty", "option_A: A")
    end
  end

  describe IELRVerify::Verdict do
    def side(status, artifacts = {}, tables = nil)
      IELRVerify::Side.new(status, { "parser.c" => "", "parser.output" => "", "stderr" => "", "status" => "exit 0\n" }.merge(artifacts), tables)
    end

    def compare(base, target, grammar = nil)
      described_class.compare(IELRVerify::Input.new("grammar", nil, nil, "", grammar), base, target).first
    end

    it "decides by correctness before it looks at changes" do
      changed = { "parser.c" => "changed" }
      expect(compare(side(:violated), side(:violated))).to eq("STILL_BROKEN")
      expect(compare(side(:proved), side(:violated, changed))).to eq("REGRESSION")
      expect(compare(side(:violated), side(:failed, changed))).to eq("REGRESSION")
      expect(compare(side(:failed), side(:violated, changed))).to eq("REGRESSION")
      expect(compare(side(:violated), side(:proved, changed))).to eq("FIXED")
      expect(compare(side(:failed), side(:unproved, changed))).to eq("CHANGED_UNPROVED")
      expect(compare(side(:proved), side(:proved))).to eq("IDENTICAL")
      expect(compare(side(:unproved), side(:unproved, changed))).to eq("CHANGED_UNPROVED")
    end

    it "does not prove a parser whose reductions may not end" do
      cycle = "%token X\n%%\ns: s | X;\n"
      hidden_left_recursion = "%token X Y\n%%\ns: e s X | Y;\ne: ;\n"
      generate("cycle" => [cycle, "ielr"], "hidden" => [hidden_left_recursion, "ielr"]).each_value do |grammar, source|
        artifacts = { "parser.c" => source, "stderr" => "", "status" => "exit 0\n" }
        judged = described_class.judge(IELRVerify::Input.new("grammar", nil, nil, "", grammar), IELRVerify::Reference.new(grammar), artifacts)

        expect([judged.status, judged.reason]).to eq([:unproved, "reductions may not end (cycle or hidden left recursion)"])
      end
    end

    it "matches failures only when their messages are the same and they can be repeated" do
      failure = { "status" => "exit 1\n" }
      expect(compare(side(:failed, failure), side(:failed, failure))).to eq("MATCHED_FAILURE")
      expect(compare(side(:failed, failure), side(:failed, failure.merge("stderr" => "other")))).to eq("TEXT_ONLY")
      ["timeout\n", "signal 11\n"].each do |status|
        expect(compare(side(:failed, "status" => status), side(:failed, "status" => status))).to eq("REGRESSION")
      end
    end

    it "does not let a changed parser pass whose tables can not be read" do
      grammar, source = parser(corpus("c01_basic"), "ielr")
      input = IELRVerify::Input.new("grammar", nil, nil, "", grammar)
      unreadable = { "parser.c" => source.sub("yypact[]", "yypact2[]"), "stderr" => "", "status" => "exit 0\n" }
      judged = described_class.judge(input, IELRVerify::Reference.new(grammar), unreadable)

      expect([judged.status, judged.reason]).to eq([:failed, "broken tables: no yypact"])
      changed = described_class.judge(input, IELRVerify::Reference.new(grammar), unreadable.merge("parser.c" => "#{unreadable['parser.c']}\n"))
      expect(compare(judged, changed)).to eq("STILL_BROKEN")
      expect(compare(judged, judged)).to eq("MATCHED_FAILURE")
    end

    it "distinguishes changes of text, of numbers and of the automaton" do
      results = generate("ielr" => [corpus("c01_basic"), "ielr"], "lalr" => [corpus("c01_basic"), "lalr"])
      grammar = results["ielr"][0]
      ielr, lalr = %w[ielr lalr].map { |type| IELRVerify::CTables.new(results[type][1], grammar) }
      comment = { "parser.c" => "other comment" }

      expect(compare(side(:proved, {}, ielr), side(:proved, comment, ielr), grammar)).to eq("TEXT_ONLY")
      expect(compare(side(:proved, {}, lalr), side(:proved, comment, ielr), grammar)).to eq("CHANGED_PROVED")
    end
  end
end
