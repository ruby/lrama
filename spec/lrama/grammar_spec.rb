# frozen_string_literal: true

require "timeout"

RSpec.describe Lrama::Grammar do
  let(:rule_counter) { Lrama::Grammar::Counter.new(0) }
  let(:grammar) { described_class.new(rule_counter, false, {}) }

  describe '#set_start_nterm' do
    let(:grammar_file) { Lrama::Lexer::GrammarFile.new("test.y", "") }

    it 'sets the start non-terminal' do
      token = Lrama::Lexer::Token::Ident.new(s_value: 'start', location: Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 1, last_line: 1, last_column: 5))
      expect { grammar.set_start_nterm(token) }.not_to raise_error
    end

    it 'raises an error if start non-terminal is already set' do
      token1 = Lrama::Lexer::Token::Ident.new(s_value: 'start1', location: Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 1, last_line: 1, last_column: 7))
      token2 = Lrama::Lexer::Token::Ident.new(s_value: 'start2', location: Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 4, first_column: 1, last_line: 4, last_column: 7))
      grammar.set_start_nterm(token1)

      expect {grammar.set_start_nterm(token2)}.to raise_error(RuntimeError, "Start non-terminal is already set to start1 (line: 1). Cannot set to start2 (line: 4).")
    end
  end

  describe '#prepare' do
    it 'excludes nonproductive alternatives from FIRST sets and retains their source rules' do
      source = <<~YACC
        %%
        start: pair pair | 'z' dead;
        pair: 'a' | %empty;
        dead: dead;
      YACC
      grammar = Lrama::Parser.new(source, 'productive.y').parse
      grammar.prepare

      start = grammar.find_symbol_by_s_value!('start')
      expect(start.first_set.map(&:name)).to eq(["'a'"])
      expect(grammar.find_rules_by_symbol!(start).size).to eq(2)
    end
  end

  describe '#eliminate_unit_rules?' do
    def eliminate_unit_rules?(define)
      described_class.new(rule_counter, Lrama::Grammar::Counter.new(0), false, define).eliminate_unit_rules?
    end

    it 'is false without the variable' do
      expect(eliminate_unit_rules?({})).to be false
    end

    it 'is true with no value, an empty value or true' do
      expect(eliminate_unit_rules?({ 'lr.eliminate-unit-rules' => nil })).to be true
      expect(eliminate_unit_rules?({ 'lr.eliminate-unit-rules' => '' })).to be true
      expect(eliminate_unit_rules?({ 'lr.eliminate-unit-rules' => 'true' })).to be true
    end

    it 'is false with false' do
      expect(eliminate_unit_rules?({ 'lr.eliminate-unit-rules' => 'false' })).to be false
    end

    it 'raises an error with any other value' do
      %w[yes no 0].each do |value|
        expect { eliminate_unit_rules?({ 'lr.eliminate-unit-rules' => value }) }
          .to raise_error(RuntimeError, "invalid value for %define Boolean variable 'lr.eliminate-unit-rules'")
      end
    end
  end

  describe '#validate!' do
    let(:grammar_file) { Lrama::Lexer::GrammarFile.new('parse.y', '') }

    context 'when all rules have valid precedence' do
      before do
        number = grammar.add_term(id: symbol_id('tNUMBER'))
        string = grammar.add_term(id: symbol_id('tSTRING'))
        grammar.add_precedence(number, 1, 10)
        grammar.add_precedence(string, 1, 11)
        grammar.fill_symbol_number
      end

      it 'does not raise error' do
        expect { grammar.validate! }.not_to raise_error
      end
    end

    context 'when a rule has precedence on lhs (which should be term)' do
      before do
        location = Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 0, last_line: 1, last_column: 4)
        nterm = grammar.add_nterm(id: symbol_id('expression'), location: location)
        grammar.add_precedence(nterm, 1, 10)
        grammar.fill_symbol_number
      end

      it 'raises error with message' do
        expect { grammar.validate! }
          .to raise_error('[BUG] Precedence expression (line: 10) is defined for nonterminal symbol (line: 1). Precedence can be defined for only terminal symbol.')
      end
    end

    context 'when multiple rules have precedence on lhs' do
      before do
        location1 = Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 0, last_line: 1, last_column: 10)
        location2 = Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 2, first_column: 0, last_line: 2, last_column: 9)
        nterm1 = grammar.add_nterm(id: symbol_id('expression'), location: location1)
        nterm2 = grammar.add_nterm(id: symbol_id('statement'), location: location2)
        grammar.add_precedence(nterm1, 1, 10)
        grammar.add_precedence(nterm2, 2, 20)
        grammar.fill_symbol_number
      end

      it 'raises error with all messages joined' do
        expected_message = "[BUG] Precedence expression (line: 10) is defined for nonterminal symbol (line: 1). Precedence can be defined for only terminal symbol.\n" \
                           '[BUG] Precedence statement (line: 20) is defined for nonterminal symbol (line: 2). Precedence can be defined for only terminal symbol.'

        expect { grammar.validate! }.to raise_error(expected_message)
      end
    end

    context 'when a rule has term as lhs' do
      before do
        lhs_term = Lrama::Grammar::Symbol.new(
          id: symbol_id('+'),
          term: true
        )
        rule = Lrama::Grammar::Rule.new(
          id: 1,
          _lhs: Lrama::Grammar::Symbol::Id.new(name: '+', kind: :ident),
          _rhs: [],
          rhs: [],
          token_code: nil,
          lineno: 15
        )
        rule.lhs = lhs_term
        grammar.rules = [rule]
      end

      it 'raises error with message' do
        expect { grammar.validate! }
          .to raise_error('rule given for +, which is a token (line: 15)')
      end
    end

    it "points to each token used as a rule's left-hand side" do
      source = <<~GRAMMAR
        %token NUM PLUS
        %%
        NUM: %empty | PLUS;
        expr: NUM;
        PLUS: %empty;
      GRAMMAR
      grammar = Lrama::Parser.new(source, "rules.y").parse
      grammar.prepare

      expect { grammar.validate! }.to raise_error(ParseError, <<~ERROR)
        rules.y:3:0: rule given for NUM, which is a token
           3 | NUM: %empty | PLUS;
             | ^~~

        rules.y:5:0: rule given for PLUS, which is a token
           5 | PLUS: %empty;
             | ^~~~
      ERROR
    end

    it "rejects a token as the explicit start symbol" do
      source = <<~GRAMMAR
        %start NUM
        %token NUM
        %%
        expr: NUM;
      GRAMMAR
      grammar = Lrama::Parser.new(source, "start.y").parse
      grammar.prepare

      expect { grammar.validate! }.to raise_error(ParseError, <<~ERROR)
        start.y:1:7: the start symbol NUM is a token
           1 | %start NUM
             |        ^~~
      ERROR
    end

    context 'when rules array is empty' do
      it 'does not raise error' do
        grammar.rules = []

        expect { grammar.validate! }.not_to raise_error
      end
    end

    context 'when there are no duplicates' do
      before do
        string = grammar.add_term(id: symbol_id('tSTRING'))
        number = grammar.add_term(id: symbol_id('tNUMBER'))
        ident = grammar.add_term(id: symbol_id('tIDENT'))
        grammar.add_left(string, 0, 7)
        grammar.add_right(number, 1, 8)
        grammar.add_nonassoc(ident, 2, 9)
        grammar.fill_symbol_number
      end

      it 'does not raise an error' do
        expect { grammar.validate! }.not_to raise_error
      end
    end

    context 'when there is one duplicate' do
      before do
        term = grammar.add_term(id: symbol_id('tSTRING'))
        grammar.add_left(term, 0, 7)
        grammar.add_precedence(term, 1, 8) # This is a duplicate
        grammar.fill_symbol_number
      end

      it 'raises an error with the correct message' do
        expected_message = "%precedence redeclaration for tSTRING (line: 8) previous declaration was %left (line: 7)"

        expect { grammar.validate! }
          .to raise_error(RuntimeError, expected_message)
      end
    end

    context 'when there are multiple duplicates of the same token' do
      before do
        term = grammar.add_term(id: symbol_id('tSTRING'))
        grammar.add_left(term, 0, 7)
        grammar.add_precedence(term, 1, 8)
        grammar.add_nonassoc(term, 3, 10)
        grammar.fill_symbol_number
      end

      it 'raises an error with all duplicate messages' do
        expected_messages = [
          "%precedence redeclaration for tSTRING (line: 8) previous declaration was %left (line: 7)",
          "%nonassoc redeclaration for tSTRING (line: 10) previous declaration was %left (line: 7)"
        ]

        expect { grammar.validate! }
          .to raise_error(RuntimeError, expected_messages.join("\n"))
      end
    end

    context 'when there are duplicates of different tokens' do
      before do
        string = grammar.add_term(id: symbol_id('tSTRING'))
        number = grammar.add_term(id: symbol_id('tNUMBER'))
        grammar.add_left(string, 0, 7)
        grammar.add_precedence(string, 1, 8)
        grammar.add_left(number, 2, 9)
        grammar.add_nonassoc(number, 3, 10)
        grammar.fill_symbol_number
      end

      it 'raises an error with messages for all duplicate tokens' do
        expect { grammar.validate! }
          .to raise_error(RuntimeError) do |error|
            expect(error.message).to include("%precedence redeclaration for tSTRING (line: 8)")
            expect(error.message).to include("%nonassoc redeclaration for tNUMBER (line: 10)")
            expect(error.message.lines.count).to eq(2)
          end
      end
    end

    context 'when the same token appears multiple times with mixed duplicates and non-duplicates' do
      before do
        string = grammar.add_term(id: symbol_id('tSTRING'))
        number = grammar.add_term(id: symbol_id('tNUMBER'))
        ident = grammar.add_term(id: symbol_id('tIDENT'))
        grammar.add_left(string, 0, 7)
        grammar.add_precedence(string, 1, 8)
        grammar.add_nonassoc(string, 2, 10)
        grammar.add_left(number, 3, 7)
        grammar.add_nonassoc(number, 4, 10)
        grammar.add_right(ident, 5, 9)
        grammar.fill_symbol_number
      end

      it 'only reports errors for duplicated tokens' do
        expect { grammar.validate! }
          .to raise_error(RuntimeError) do |error|
            expect(error.message).to include("tSTRING")
            expect(error.message).to include("tNUMBER")
            expect(error.message).not_to include("tIDENT")
          end
      end
    end
  end

  describe '#no_inline' do
    it 'defaults to false' do
      expect(grammar.no_inline).to be false
    end

    it 'can be set to true' do
      grammar.no_inline = true
      expect(grammar.no_inline).to be true
    end

    it 'prepares recursive inline rules as ordinary nonterminals' do
      source = <<~GRAMMAR
        %rule %inline repeat: 'x' repeat | %empty ;
        %%
        program: repeat ;
      GRAMMAR
      grammar = Lrama::Parser.new(source, "repeat.y").parse
      grammar.no_inline = true
      grammar.prepare
      alternatives = grammar.rules.select { |rule| rule.lhs.name == "repeat" }
      expect(alternatives.map { |rule| rule.rhs.map(&:name) }).to eq([["'x'", "repeat"], []])
    end

    it 'instantiates inline rules by arity, including rules from the standard library' do
      source = <<~GRAMMAR
        %token X Y
        %rule %inline helper: X ;
        %rule %inline helper(A): A ;
        %rule %inline helper(A, B): B A ;
        %%
        program: helper helper(X) helper(X, Y) ioption(X) ;
      GRAMMAR
      grammar = Lrama::Parser.new(source, "overloads.y").parse
      path = Lrama::Command::STDLIB_FILE_PATH
      stdlib = Lrama::Parser.new(File.read(path), path).parse
      grammar.prepend_parameterized_rules(stdlib.parameterized_rules)
      grammar.no_inline = true
      grammar.prepare

      rules = grammar.rules.group_by { |rule| rule.lhs.name }
      expect(rules.fetch("program").first.rhs.map(&:name)).to eq(["helper", "helper_X", "helper_X_Y", "ioption_X"])
      expect(rules.fetch("helper_X_Y").first.rhs.map(&:name)).to eq(["Y", "X"])
      expect(rules.fetch("ioption_X").map { |rule| rule.rhs.map(&:name) }).to eq([[], ["X"]])
    end
  end

  describe 'parameterized rules' do
    def rules_of(source, name)
      grammar = Lrama::Pipeline.new.build_grammar(source, "rules.y")
      grammar.rules.select { |rule| rule.lhs.name == name }.map { |rule| rule.rhs.map(&:name) }
    end

    it 'expands an inline rule with parameters inside an ordinary one' do
      source = <<~GRAMMAR
        %token A B
        %rule %inline pair(X, Y): X Y ;
        %rule wrapped(X): pair(X, B) | ioption(X) B ;
        %%
        program: wrapped(A) option(pair(A, A)) ;
      GRAMMAR

      expect(rules_of(source, "wrapped_A")).to eq([%w[A B], %w[B], %w[A B]])
      expect(rules_of(source, "option_pair_A_A")).to eq([[], %w[A A]])
    end

    it 'applies a suffix to the use of a parameterized rule' do
      source = <<~GRAMMAR
        %union { int i; }
        %token <i> A
        %rule block(X): '{' terminated(X, ';')* '}' ;
        %%
        program: preceded('=', A)?[value]<i> block(delimited('(', A, ')')+) { use($value); } ;
      GRAMMAR
      expanded = source
        .sub("terminated(X, ';')*", "list(terminated(X, ';'))")
        .sub("preceded('=', A)?", "option(preceded('=', A))")
        .sub("delimited('(', A, ')')+", "nonempty_list(delimited('(', A, ')'))")

      grammars = [source, expanded].map { |text| Lrama::Pipeline.new.build_grammar(text, "suffix.y") }
      rules = grammars.map do |grammar|
        grammar.rules.map { |rule| [rule.lhs.id.name, rule.rhs.map { |symbol| symbol.id.name }, rule.translated_code(grammar)] }
      end
      expect(rules.fetch(0)).to eq(rules.fetch(1))
    end

    it 'uses the last definition of a rule, inline or not' do
      source = <<~GRAMMAR
        %token A B
        %rule ioption(X): X B ;
        %%
        program: ioption(A) ;
      GRAMMAR

      expect(rules_of(source, "program")).to eq([%w[ioption_A]])
      expect(rules_of(source, "ioption_A")).to eq([%w[A B]])
    end

    it 'names an instance after the arguments of the call' do
      source = <<~GRAMMAR
        %token X Y Z
        %rule swap(X, Y): Y X ;
        %%
        program: swap(Y, X) swap(Z, X) ;
      GRAMMAR

      expect(rules_of(source, "program")).to eq([%w[swap_Y_X swap_Z_X]])
    end

    ["pair(A, A)", "pair(option(A), option(B))"].each do |call|
      it "tells the parameters of #{call} apart in an action" do
        [["", false], ["%inline ", false], ["%inline ", true]].each do |inline, no_inline|
          source = <<~GRAMMAR
            %token A B
            %rule #{inline}pair(X, Y): X Y { $$ = $X - $Y; } ;
            %%
            program: #{call} ;
          GRAMMAR

          grammar = Lrama::Pipeline.new.build_grammar(source, "pair.y", no_inline: no_inline)
          codes = grammar.rules.map { |rule| rule.translated_code(grammar) }.compact
          expect(codes).to include(/\(yyvsp\[-\d\]\) - \(yyvsp\[0\]\)/)
        end
      end
    end

    it 'tells the parameters apart in a midrule action' do
      source = <<~GRAMMAR
        %token A
        %rule pair(X, Y): X { first($X, @X.first_line); } Y { $$ = $Y; } ;
        %%
        program: pair(A, A) ;
      GRAMMAR

      grammar = Lrama::Pipeline.new.build_grammar(source, "pair.y")
      codes = grammar.rules.map { |rule| rule.translated_code(grammar) }.compact.map(&:strip)
      expect(codes).to include("first((yyvsp[0]), (yylsp[0]).first_line);", "(yyval) = (yyvsp[0]);")
    end

    it 'rejects a name which two symbols of a parameterized rule share' do
      source = <<~GRAMMAR
        %token A
        %rule twice(X): X X { $$ = $X; } ;
        %%
        program: twice(A) ;
      GRAMMAR

      expect { Lrama::Pipeline.new.build_grammar(source, "twice.y") }.to raise_error(/twice\.y:2:27: Referring symbol `A` is duplicated/)
    end

    it 'applies a parameter that stands for a rule' do
      source = <<~GRAMMAR
        %token A B
        %rule %inline twice(X): X X ;
        %rule %inline apply_inline(F, X): F(X) ;
        %rule apply(F, X): B F(X) ;
        %%
        program: apply(twice, A) apply_inline(twice, B) ;
      GRAMMAR

      expect(rules_of(source, "program")).to eq([%w[apply_twice_A B B]])
      expect(rules_of(source, "apply_twice_A")).to eq([%w[B A A]])
    end

    ["list*", "list(list)"].each do |call|
      it "calls the rule in #{call} when a parameter named list stands for a symbol" do
        ["", "%inline "].each do |inline|
          source = <<~GRAMMAR
            %token A B
            %rule #{inline}block(list): B #{call} ;
            %%
            program: B block(A) ;
          GRAMMAR

          grammar = Lrama::Pipeline.new.build_grammar(source, "shadow.y")
          expect(grammar.rules.flat_map { |rule| rule.rhs.map { |symbol| symbol.id.name } }).to include("list_A")
        end
      end
    end

    it 'prefers the rule passed as an argument to a rule named like the parameter' do
      source = <<~GRAMMAR
        %token A B
        %rule wrap(X): '(' X ')' ;
        %rule twice(X): X X ;
        %rule %inline apply(wrap, X): wrap(X) ;
        %%
        program: apply(twice, A) ;
      GRAMMAR

      expect(rules_of(source, "program")).to eq([%w[twice_A]])
    end

    it 'locates an argument that is not a rule' do
      source = <<~GRAMMAR
        %token A
        %rule apply(F): F(A) ;
        %%
        program: apply(A) ;
      GRAMMAR

      expect { Lrama::Pipeline.new.build_grammar(source, "argument.y") }
        .to raise_error(/\Aargument\.y:4:15: The argument for 'F' must be the name of a parameterized rule\.$/)
    end

    {
      "list(A, one)" => "arity.y:5:9: Invalid number of arguments. `list` takes 1 or 3 arguments, but 2 are given",
      "separated_list(A, A, A)" => "arity.y:5:9: Invalid number of arguments. `separated_list` takes 2 or 5 arguments, but 3 are given",
      "preceded(A)" => "arity.y:5:9: Invalid number of arguments. `preceded` takes 2 arguments, but 1 is given",
      "option(one(A, A))" => "arity.y:5:16: Invalid number of arguments. `one` takes 1 argument, but 2 are given",
      "nonempty_list(A, one, one)" => "arity.y:5:31: The argument for 'append' is called with 2 arguments. `one` takes 1 argument, but 2 are given",
      "unknown(A)" => "arity.y:5:9: Parameterized rule does not exist. `unknown`"
    }.each do |call, message|
      it "reports the location and the accepted number of arguments of #{call}" do
        source = <<~GRAMMAR
          %token A

          %rule %inline one(X): X ;
          %%
          program: #{call} ;
        GRAMMAR

        expect { Lrama::Pipeline.new.build_grammar(source, "arity.y") }.to raise_error(/\A#{Regexp.escape(message)}$/)
      end
    end

    it 'gives an instance the type of the value which its actions pass on' do
      source = <<~GRAMMAR
        %union { int i; char *s; }
        %token <i> A
        %token <s> B "b"
        %rule second(X, Y): X Y { $$ = $2; } ;
        %%
        program: second(A, B) second(B, second(B, A)) option("b") { use($1, $2, $3); } ;
      GRAMMAR

      grammar = Lrama::Pipeline.new.build_grammar(source, "types.y")
      tags = grammar.nterms.map { |nterm| [nterm.name, nterm.tag&.member] }.to_h
      expect(tags).to include("second_A_B" => "s", "second_B_A" => "i", "second_B_second_B_A" => "i", 'option_"b"' => "s")
    end

    [%w[i s], %w[s i]].each do |first, second|
      it "rejects <#{second}> after <#{first}> on the same instance" do
        source = <<~GRAMMAR
          %union { int i; const char *s; }
          %token <i> A
          %token B C
          %%
          program: option(A)<#{first}> B
          | C option(A)<#{second}> ;
        GRAMMAR

        expect { Lrama::Pipeline.new.build_grammar(source, "types.y") }.to raise_error(ParseError) do |error|
          expect(error.message).to include(
            "types.y:6:4: Conflicting tag <#{second}> for parameterized rule instance `option(A)`",
            "types.y:5:9: previous instantiation has tag <#{first}>"
          )
        end
      end
    end

    it "rejects a first use that conflicts with the declared type of the instance" do
      source = <<~GRAMMAR
        %union { int i; const char *s; }
        %token <i> A
        %type <i> option_A
        %%
        program: option(A)<s> option(A)<i> ;
      GRAMMAR

      expect { Lrama::Pipeline.new.build_grammar(source, "types.y") }.to raise_error(ParseError) do |error|
        expect(error.message).to include(
          "types.y:5:9: Conflicting tag <s> for parameterized rule instance `option(A)`",
          "types.y:3:6: `option_A` declared with tag <i>"
        )
      end
    end

    [["<i> ", "has tag <i>"], ["", "has no tag"]].each do |token_tag, previous_type|
      it "rejects an incompatible nested use when the first instance #{previous_type}" do
        source = <<~GRAMMAR
          %union { int i; const char *s; }
          %token #{token_tag}A
          %rule wrapped(X): X?<s> ';' ;
          %%
          program: option(A) | '-' wrapped(A) ;
        GRAMMAR

        expect { Lrama::Pipeline.new.build_grammar(source, "types.y") }.to raise_error(ParseError) do |error|
          expect(error.message).to include(
            "types.y:3:18: Conflicting tag <s> for parameterized rule instance `option(A)`",
            "types.y:5:9: previous instantiation #{previous_type}"
          )
        end
      end
    end

    it 'reuses a tagged instance for another use of the same tag and for untagged recursion' do
      source = <<~GRAMMAR
        %union { int i; }
        %token A
        %%
        program: list(A)<i> '+' | '-' list(A)<i> ;
      GRAMMAR

      expect(rules_of(source, "list_A")).to contain_exactly([], %w[list_A A])
    end

    it 'infers a type once when many alternatives lead to the same use' do
      rules = (1..40).map { |i| "%rule pass#{i}(X): pass#{i + 1}(X) { $$ = $1; } | T#{i} pass#{i + 1}(X) { $$ = $2; } ;" }
      source = <<~GRAMMAR
        %union { int i; }
        %token <i> A
        %token #{(1..40).map { |i| "T#{i}" }.join(" ")}
        #{rules.join("\n")}
        %rule pass41(X): X { $$ = $1; } ;
        %%
        program: pass1(A) { use($1); } ;
      GRAMMAR

      grammar = Timeout.timeout(10) { Lrama::Pipeline.new.build_grammar(source, "types.y") }
      expect(grammar.nterms.find { |nterm| nterm.name == "pass1_A" }.tag.member).to eq("i")
    end

    it 'does not need a type for a value which nothing reads' do
      source = <<~GRAMMAR
        %union { int i; }
        %token A
        %%
        program: delimited('(', A, ')') list(preceded(A, A)) ;
      GRAMMAR

      expect { Lrama::Pipeline.new.build_grammar(source, "values.y") }.not_to raise_error
    end

    it 'reports an expansion that does not end' do
      ["nest(list(X))", "nest(both(X, X))", "nest(wrap(X))"].each do |instance|
        source = <<~GRAMMAR
          %token A
          %rule both(X, Y): X Y ;
          %rule %inline wrap(X): '(' X ')' ;
          %rule nest(X): X | #{instance} ';' ;
          %%
          program: nest(A) ;
        GRAMMAR

        expect { Lrama::Pipeline.new.build_grammar(source, "nest.y") }.to raise_error(/\Anest\.y:4:19: Expansion of parameterized rule `nest` exceeds 200 symbols$/)
      end
    end

    it 'reports an expansion that does not end while inferring its type' do
      source = <<~GRAMMAR
        %union { int i; }
        %token <i> A
        %rule nest(X): nest(list(X)) { $$ = $1; } | nest(option(X)) { $$ = $1; } | X ;
        %%
        program: nest(A) ;
      GRAMMAR

      expect { Timeout.timeout(10) { Lrama::Pipeline.new.build_grammar(source, "nest.y") } }.to raise_error(/\Anest\.y:3:15: Expansion of parameterized rule `nest` exceeds 200 symbols$/)
    end

    it 'rejects a midrule action in an inline rule' do
      source = <<~GRAMMAR
        %rule %inline helper: 'a' { first(); } 'b' { second(); } ;
        %%
        program: helper ;
      GRAMMAR

      expect { Lrama::Pipeline.new.build_grammar(source, "midrule.y") }.to raise_error(ParseError, /\Amidrule\.y:1:27: Midrule actions are not supported in inline rule 'helper'$/)
    end
  end

  describe '#prepare' do
    context 'when an inline alternative is empty' do
      let(:source) do
        <<~GRAMMAR
          %rule %inline opt: %empty | '-' ;
          %rule observe(X): X { seen(@1); } ;
          %rule pass(X): X ;
          %rule ignore(X): 'y' ;
          %%
          program: #{entry} ;
          expr: opt 'x' ;
        GRAMMAR
      end
      let(:grammar) { Lrama::Parser.new(source, "locations.y").parse }
      let(:empty_alternative) { grammar.rules.find { |rule| rule.lhs.name == "expr" && rule.rhs.size == 1 } }

      context 'when another ordinary rule uses locations' do
        let(:entry) { "expr { seen(@1); }" }

        it 'preserves the default location of the expanded rule' do
          grammar.prepare
          expect(empty_alternative.token_code.s_value).to include("YYLLOC_DEFAULT")
        end
      end

      context 'when an instantiated parameterized rule uses locations' do
        let(:entry) { "pass(observe(expr))" }

        it 'preserves the default location of the expanded rule' do
          grammar.prepare
          expect(empty_alternative.token_code.s_value).to include("YYLLOC_DEFAULT")
        end
      end

      context 'when only a later inline alternative uses locations' do
        let(:source) do
          <<~GRAMMAR
            %rule %inline opt: %empty | '-' { seen(@$); } ;
            %%
            expr: opt 'x' ;
          GRAMMAR
        end

        it 'computes the default location for the earlier empty alternative' do
          grammar.prepare
          expect(empty_alternative.token_code&.s_value).to include("YYLLOC_DEFAULT")
        end
      end

      context 'when a parameterized rule with locations is never instantiated' do
        let(:entry) { "expr ignore(observe(expr))" }

        it 'keeps the lexer signature without a location argument' do
          grammar.prepare
          expect(grammar.locations).to be(false)
          expect(empty_alternative.token_code).to be_nil
        end
      end
    end

    it 'allows a start symbol with a parameterized inline rule of the same name' do
      source = <<~GRAMMAR
        %rule %inline first(X): X ;
        %start first
        %%
        first: first 'x' | 'x' ;
      GRAMMAR
      grammar = Lrama::Parser.new(source, "start.y").parse
      expect { grammar.prepare }.not_to raise_error
    end

    it 'points to the reference that closes an inline cycle' do
      source = <<~GRAMMAR
        %rule %inline a: b ;
        %rule %inline b: a ;
        %%
        program: a ;
      GRAMMAR
      grammar = Lrama::Parser.new(source, "cycle.y").parse
      expect { grammar.prepare }.to raise_error(
        Lrama::Grammar::Inline::Validator::RecursiveInlineError, /cycle\.y:2:17: .*a -> b -> a/
      )
    end

    it 'points to the inline symbol in the start directive' do
      source = <<~GRAMMAR
        %rule %inline first: 'x' ;
        %start first
        %%
        program: first ;
      GRAMMAR
      grammar = Lrama::Parser.new(source, "start.y").parse
      expect { grammar.prepare }.to raise_error(
        Lrama::Grammar::Inline::Validator::StartSymbolInlineError, /start\.y:2:7: Start symbol 'first'/
      )
    end
  end
end
