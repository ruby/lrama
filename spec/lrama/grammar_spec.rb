# frozen_string_literal: true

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

  describe '#add_lexer_context' do
    before do
      64.times { |index| grammar.add_lexer_context(name: "CTX#{index}", symbols: []) }
    end

    it 'supports all 64 context bits' do
      expect(grammar.lexer_contexts.fetch("CTX63").bitmask).to eq(1 << 63)
    end

    it 'rejects a context that exceeds the generated mask capacity' do
      expect { grammar.add_lexer_context(name: "OVERFLOW", symbols: []) }
        .to raise_error("%lexer-context supports at most 64 distinct contexts")
      expect(grammar.lexer_contexts.size).to eq(64)
    end

    it 'allows an existing context to be extended at capacity' do
      symbol = Lrama::Lexer::Token::Ident.new(s_value: "NUM")
      context = grammar.add_lexer_context(name: "CTX63", symbols: [symbol])

      expect(context.symbols).to eq([symbol])
      expect(grammar.lexer_contexts.size).to eq(64)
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
          .to raise_error('[BUG] LHS of + -> ε (line: 15) is terminal symbol. It should be nonterminal symbol.')
      end
    end

    context 'when multiple rules have term as lhs' do
      before do
        lhs1 = Lrama::Grammar::Symbol.new(id: symbol_id('+'), term: true)
        lhs2 = Lrama::Grammar::Symbol.new(id: symbol_id('expr'), term: false)
        lhs3 = Lrama::Grammar::Symbol.new(id: symbol_id('-'), term: true)
        rule1 = Lrama::Grammar::Rule.new(
          id: 1,
          _lhs: Lrama::Grammar::Symbol::Id.new(name: '+', kind: :ident),
          rhs: [],
          token_code: nil,
          lineno: 15
        )
        rule2 = Lrama::Grammar::Rule.new(
          id: 2,
          _lhs: Lrama::Grammar::Symbol::Id.new(name: 'expr', kind: :ident),
          rhs: [],
          token_code: nil,
          lineno: 20
        )
        rule3 = Lrama::Grammar::Rule.new(
          id: 3,
          _lhs: Lrama::Grammar::Symbol::Id.new(name: '-', kind: :ident),
          rhs: [],
          token_code: nil,
          lineno: 25
        )
        rule1.lhs = lhs1
        rule2.lhs = lhs2
        rule3.lhs = lhs3

        grammar.rules = [rule1, rule2, rule3]
      end

      it 'raises error with all messages joined' do
        expected_message = "[BUG] LHS of + -> ε (line: 15) is terminal symbol. It should be nonterminal symbol.\n" \
                            '[BUG] LHS of - -> ε (line: 25) is terminal symbol. It should be nonterminal symbol.'

        expect { grammar.validate! }
          .to raise_error(expected_message)
      end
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

    context 'when PSLR state member is not a valid C identifier' do
      before do
        grammar.define = {
          'lr.type' => 'pslr',
          'api.pslr.state-member' => 'current-state'
        }
      end

      it 'raises an error with the invalid member name' do
        expect { grammar.validate! }
          .to raise_error(RuntimeError, '%define api.pslr.state-member must be a valid C identifier, got "current-state".')
      end
    end

    context 'when PSLR max states is not an integer' do
      before do
        grammar.define = {
          'lr.type' => 'pslr',
          'pslr.max-states' => 'many'
        }
      end

      it 'raises an error with the invalid value' do
        expect { grammar.validate! }
          .to raise_error(RuntimeError, '%define pslr.max-states must be an integer, got "many".')
      end
    end

    context 'when PSLR max state ratio is smaller than one' do
      before do
        grammar.define = {
          'lr.type' => 'pslr',
          'pslr.max-state-ratio' => '0.5'
        }
      end

      it 'raises an error with the invalid ratio' do
        expect { grammar.validate! }
          .to raise_error(RuntimeError, '%define pslr.max-state-ratio must be greater than or equal to 1.0, got "0.5".')
      end
    end

    it "rejects a PSLR max state ratio that overflows to infinity" do
      grammar.define = { "lr.type" => "pslr", "pslr.max-state-ratio" => "1e9999" }

      expect { grammar.validate! }.to raise_error(/pslr.max-state-ratio.*finite/)
    end

    context 'when pslr.tables has an unknown value' do
      before do
        grammar.define = {
          'lr.type' => 'pslr',
          'pslr.tables' => 'lalr'
        }
      end

      it 'raises an error' do
        expect { grammar.validate! }
          .to raise_error(RuntimeError, '%define pslr.tables must be "ielr" or "canonical-lr", got "lalr".')
      end
    end

    context "with PSLR token actions" do
      def build_grammar(actions)
        Lrama::Pipeline.new.build_grammar(<<~GRAMMAR, "actions.y")
          %define lr.type pslr
          %token-action #{actions}
          %token END 0
          %token-pattern A /a/
          %%
          start: item '+';
          item: A;
        GRAMMAR
      end

      it "allows actions on later declarations, including a renamed end token" do
        grammar = build_grammar("A { mark(); } END { finish(); }")
        expect(grammar.token_actions.map(&:token_name)).to eq(%w[A END])
      end

      it "rejects an action on an undefined token" do
        expect { build_grammar("MISSING { mark(); }") }.to raise_error(/%token-action MISSING.*terminal.*line 2/)
      end

      it "rejects an action on a nonterminal" do
        expect { build_grammar("item { mark(); }") }.to raise_error(/%token-action item.*terminal.*line 2/)
      end

      it "rejects a second action on the same token" do
        expect { build_grammar("A { first(); }\n%token-action A { second(); }") }
          .to raise_error(/duplicate %token-action for A.*line 3/)
      end
    end

    context 'when a layout token appears in a grammar rule' do
      it 'raises an error' do
        y = <<~GRAMMAR
          %define lr.type pslr
          %token-pattern ID /[a-z]+/
          %token-pattern YYLAYOUT_WS /[ ]+/
          %%
          program: ID YYLAYOUT_WS ID
        GRAMMAR
        grammar = Lrama::Parser.new(y, "layout_in_rule.y").parse
        grammar.prepare

        expect { grammar.validate! }
          .to raise_error(RuntimeError, /layout token YYLAYOUT_WS must not appear in a grammar rule/)
      end
    end
  end

  it "rejects lexer context names that cannot be used in generated C macros" do
    expect { grammar.add_lexer_context(name: "in-string", symbols: []) }
      .to raise_error(/%lexer-context.*C identifier/)
  end

  describe "#finalize_lexical_declarations!" do
    it "resolves quoted aliases to canonical token ids" do
      grammar = Lrama::Parser.new(<<~GRAMMAR, "lex_prec_alias.y").parse
        %token-pattern ID /[a-z]+/ "identifier"
        %token-pattern IF /if/ "if"
        %lex-prec "identifier" <~ "if"
        %%
        start: ID | IF ;
      GRAMMAR
      grammar.prepare
      grammar.validate!

      grammar.finalize_lexical_declarations!

      expect(grammar.lex_prec.rules.map {|rule| [rule.left_name, rule.right_name] }).to eq([["ID", "IF"]])
      expect(grammar.lex_prec.identity_precedes?("IF", "ID")).to be true
      expect(grammar.lex_prec.longest_pair?("ID", "IF")).to be true
    end

    it "keeps the token selected by an alias when a later pattern replaces the alias" do
      grammar = Lrama::Pipeline.new.build_grammar(<<~GRAMMAR, "replaced_alias.y")
        %define lr.type pslr
        %token A "before"
        %lex-prec "before" <- B
        %token-pattern A /a/ "after" B /b/
        %%
        start: A | B;
      GRAMMAR
      grammar.finalize_lexical_declarations!

      expect(grammar.lex_prec.identity_precedes?("B", "A")).to be true
    end

    it "distinguishes an alias from a symbol set named after its token" do
      grammar = Lrama::Pipeline.new.build_grammar(<<~GRAMMAR, "alias_and_set.y")
        %define lr.type pslr
        %token-pattern A /a/ "letter" B /b/ C /c/
        %symbol-set A B
        %lex-prec "letter" <- C
        %%
        start: A | B | C;
      GRAMMAR
      grammar.finalize_lexical_declarations!

      expect(grammar.lex_prec.rules.map(&:left_name)).to eq(["A"])
    end

    it "resolves an alias first mentioned before its token pattern" do
      grammar = Lrama::Parser.new(<<~GRAMMAR, "forward_alias.y").parse
        %symbol-set words "word"
        %lex-prec words -~ "word"
        %lex-tie "word" OTHER
        %token-pattern OTHER /other/
        %token-pattern WORD /word/ "word"
        %%
        start: "word";
      GRAMMAR
      grammar.prepare
      grammar.validate!
      grammar.finalize_lexical_declarations!

      expect(grammar.rules.last.rhs).to eq([grammar.find_symbol_by_s_value!("WORD")])
      expect(grammar.lex_prec.rules.map(&:left_name)).to eq(["WORD"])
      grammar.finalize_lexical_ties!(Lrama::ScannerFSA.new(grammar.token_patterns))
      expect(grammar.lex_tie.tied?("WORD", "OTHER")).to be true
    end

    it "merges a forward literal into a token when its pattern replaces an alias" do
      grammar = Lrama::Parser.new(<<~GRAMMAR, "replacement_alias.y").parse
        %token WORD "old"
        %symbol-set words "word"
        %token-pattern WORD /word/ "word"
        %%
        start: "word";
      GRAMMAR
      grammar.prepare
      grammar.validate!

      expect(grammar.rules.last.rhs).to eq([grammar.find_symbol_by_s_value!("WORD")])
      expect(grammar.terms.map(&:name)).not_to include('"word"')
    end

    it "resolves aliases in symbol sets and keeps literal terminals" do
      grammar = Lrama::Parser.new(<<~GRAMMAR, "symbol_set_alias.y").parse
        %token-pattern ID /[a-z]+/
        %token-pattern IF /if/ "if"
        %symbol-set keywords "if" ';'
        %lex-prec ID <~ keywords
        %%
        start: ID | IF | ';' ;
      GRAMMAR
      grammar.prepare
      grammar.validate!

      grammar.finalize_lexical_declarations!

      expect(grammar.symbol_sets.fetch("keywords").map(&:s_value)).to eq(["IF", "';'"])
      expect(grammar.lex_prec.rules.map {|rule| [rule.left_name, rule.right_name] }).to eq([["ID", "IF"], ["ID", "';'"]])
    end

    it "expands yyall after later token patterns and implicit literals are registered" do
      grammar = Lrama::Parser.new(<<~GRAMMAR, "lex_prec_yyall.y").parse
        %lex-prec yyall -~ yyall
        %token-pattern IF /if/ "if"
        %%
        start: IF ';' ;
      GRAMMAR
      grammar.prepare
      grammar.validate!
      grammar.synthesize_implicit_literal_token_patterns!

      grammar.finalize_lexical_declarations!

      expect(grammar.lex_prec.rules.map {|rule| [rule.left_name, rule.right_name] }).to contain_exactly(
        ["IF", "IF"], ["IF", "';'"], ["';'", "IF"], ["';'", "';'"]
      )
    end
  end

  describe "#finalize_lexical_ties!" do
    def build_pslr_grammar(source)
      grammar = Lrama::Parser.new(source, "lex_tie.y").parse
      grammar.prepare
      grammar.validate!
      grammar
    end

    it "keeps token-token ties even without a scanner conflict" do
      grammar = build_pslr_grammar(<<~GRAMMAR)
        %define lr.type pslr
        %token-pattern A /a/
        %token-pattern B /b/
        %lex-tie A B
        %%
        start: A | B ;
      GRAMMAR

      grammar.finalize_lexical_ties!(Lrama::ScannerFSA.new(grammar.token_patterns))

      expect(grammar.lex_tie.tied?("A", "B")).to be true
    end

    it "preserves transitive ties through terminals without scanner patterns" do
      grammar = build_pslr_grammar(<<~GRAMMAR)
        %define lr.type pslr
        %token ID NAME
        %token-pattern IF /if/
        %lex-tie ID NAME
        %lex-tie NAME IF
        %lex-no-tie yyall yyall
        %%
        start: ID | NAME | IF ;
      GRAMMAR

      grammar.finalize_lexical_ties!(Lrama::ScannerFSA.new(grammar.token_patterns))

      %w[ID NAME IF].each do |name|
        expect(grammar.lex_tie.tied_names(name)).to contain_exactly("ID", "NAME", "IF")
      end
    end

    it "rejects no-ties conflicting with transitive ties through external terminals" do
      grammar = build_pslr_grammar(<<~GRAMMAR)
        %define lr.type pslr
        %token ID NAME
        %token-pattern IF /if/
        %lex-tie ID NAME
        %lex-tie NAME IF
        %lex-no-tie ID IF
        %%
        start: ID | NAME | IF ;
      GRAMMAR

      expect do
        grammar.finalize_lexical_ties!(Lrama::ScannerFSA.new(grammar.token_patterns))
      end.to raise_error(RuntimeError, /%lex-no-tie ID IF conflicts/)
    end

    ["lex-tie", "lex-no-tie"].each do |directive|
      ['"if"', "keywords"].each do |operand|
        it "resolves #{directive} aliases in #{operand}" do
          grammar = build_pslr_grammar(<<~GRAMMAR)
            %define lr.type pslr
            %token-pattern ID /[a-z]+/ "identifier"
            %token-pattern IF /if/ "if"
            %symbol-set keywords "if"
            %#{directive} "identifier" #{operand}
            %%
            start: ID | IF ;
          GRAMMAR

          expect(grammar.lex_tie.declarations.first.groups.map(&:names)).to eq([["ID"], ["IF"]])
          grammar.finalize_lexical_ties!(Lrama::ScannerFSA.new(grammar.token_patterns))

          expect(grammar.lex_tie.tied?("ID", "IF")).to eq(directive == "lex-tie")
          expect(grammar.lex_tie.no_tie?("ID", "IF")).to eq(directive == "lex-no-tie")
        end
      end

      it "expands #{directive} yyall after implicit literal synthesis" do
        grammar = build_pslr_grammar(<<~GRAMMAR)
          %define lr.type pslr
          %#{directive} yyall yyall
          %token-pattern PLUSPLUS /\\+\\+/
          %%
          start: PLUSPLUS | '+' ;
        GRAMMAR
        grammar.synthesize_implicit_literal_token_patterns!

        grammar.finalize_lexical_ties!(Lrama::ScannerFSA.new(grammar.token_patterns))

        expect(grammar.lex_tie.tied?("PLUSPLUS", "'+'")).to eq(directive == "lex-tie")
        expect(grammar.lex_tie.no_tie?("PLUSPLUS", "'+'")).to eq(directive == "lex-no-tie")
      end
    end

    it "limits set-set ties to scanner-conflicting pairs" do
      grammar = build_pslr_grammar(<<~GRAMMAR)
        %define lr.type pslr
        %token-pattern RANGLE />/
        %token-pattern RSHIFT />>/
        %token-pattern DOT /\\./
        %token-pattern COMMA /,/
        %symbol-set punct RANGLE RSHIFT DOT COMMA
        %lex-tie punct punct
        %%
        start: RANGLE | RSHIFT | DOT | COMMA ;
      GRAMMAR

      grammar.finalize_lexical_ties!(Lrama::ScannerFSA.new(grammar.token_patterns))

      expect(grammar.lex_tie.tied?("RANGLE", "RSHIFT")).to be true
      expect(grammar.lex_tie.tied?("DOT", "COMMA")).to be false
    end

    it "limits set-token ties to scanner-conflicting pairs" do
      grammar = build_pslr_grammar(<<~GRAMMAR)
        %define lr.type pslr
        %token-pattern ID /[a-z]+/
        %token-pattern KW_IF /if/
        %token-pattern KW_WHILE /while/
        %token-pattern PLUS /\\+/
        %symbol-set keywords KW_IF KW_WHILE
        %lex-tie ID keywords
        %lex-tie PLUS keywords
        %%
        start: ID | KW_IF | KW_WHILE | PLUS ;
      GRAMMAR

      grammar.finalize_lexical_ties!(Lrama::ScannerFSA.new(grammar.token_patterns))

      expect(grammar.lex_tie.tied?("ID", "KW_IF")).to be true
      expect(grammar.lex_tie.tied?("ID", "KW_WHILE")).to be true
      expect(grammar.lex_tie.tied?("PLUS", "KW_IF")).to be false
      expect(grammar.lex_tie.tied?("PLUS", "KW_WHILE")).to be false
    end

    it "limits yyall ties to scanner-conflicting pairs" do
      grammar = build_pslr_grammar(<<~GRAMMAR)
        %define lr.type pslr
        %token-pattern PLUS /\\+/
        %token-pattern PLUSPLUS /\\+\\+/
        %token-pattern DOT /\\./
        %token-pattern SLASH /\\//
        %lex-tie yyall yyall
        %%
        start: PLUS | PLUSPLUS | DOT | SLASH ;
      GRAMMAR

      grammar.finalize_lexical_ties!(Lrama::ScannerFSA.new(grammar.token_patterns))

      expect(grammar.lex_tie.tied?("PLUS", "PLUSPLUS")).to be true
      expect(grammar.lex_tie.tied?("DOT", "SLASH")).to be false
      expect(grammar.lex_tie.tied?("PLUS", "DOT")).to be false
      expect(grammar.lex_tie.tied?("SLASH", "PLUSPLUS")).to be false
    end

    it "lets a specific tie override generic yyall no-tie" do
      grammar = build_pslr_grammar(<<~GRAMMAR)
        %define lr.type pslr
        %token-pattern IF /if/
        %token-pattern ID /[a-z]+/
        %symbol-set keywords IF
        %lex-no-tie yyall yyall
        %lex-tie ID keywords
        %%
        start: IF | ID ;
      GRAMMAR

      grammar.finalize_lexical_ties!(Lrama::ScannerFSA.new(grammar.token_patterns))

      expect(grammar.lex_tie.tied?("ID", "IF")).to be true
      expect(grammar.lex_tie.no_tie?("ID", "IF")).to be false
    end

    it "rejects a direct no-tie that conflicts with transitive ties" do
      grammar = build_pslr_grammar(<<~GRAMMAR)
        %define lr.type pslr
        %token-pattern A /a/
        %token-pattern B /a/
        %token-pattern C /a/
        %lex-tie A B
        %lex-tie B C
        %lex-no-tie A C
        %%
        start: A | B | C ;
      GRAMMAR

      expect do
        grammar.finalize_lexical_ties!(Lrama::ScannerFSA.new(grammar.token_patterns))
      end.to raise_error(RuntimeError, /%lex-no-tie A C conflicts/)
    end
  end

  describe "#uncovered_pslr_terminals" do
    it "requires patterns for input terminals and skips precedence-only symbols" do
      grammar = Lrama::Parser.new(<<~GRAMMAR, "precedence_only.y").parse
        %define lr.type pslr
        %define api.pslr.lexer generated
        %token-pattern NUM /[0-9]+/
        %precedence UMINUS
        %precedence OP
        %%
        expr: NUM | '-' expr %prec UMINUS | expr OP expr;
      GRAMMAR
      grammar.prepare
      grammar.synthesize_implicit_literal_token_patterns!

      expect(grammar.uncovered_pslr_terminals).to eq(["OP"])
    end
  end

  describe "#synthesize_implicit_literal_token_patterns!" do
    it "matches the decoded bytes of a quoted string literal" do
      grammar = Lrama::Parser.new(<<~'GRAMMAR', "implicit_string.y").parse
        %define lr.type pslr
        %symbol-set delimiters "\n\042\\\x2b\u002e"
        %%
        start: "\n\042\\\x2b\u002e";
      GRAMMAR
      grammar.prepare
      grammar.synthesize_implicit_literal_token_patterns!

      scanner = Lrama::ScannerFSA.new(grammar.token_patterns)
      literal = grammar.rules.last.rhs.first.name
      expect(scanner.scan("\n\"\\+.").map { |match| match[:token].name }).to eq([literal])
      expect(scanner.scan(literal[1..-2])).to be_empty
    end

    it "adds exact-match token patterns for character literal terminals" do
      grammar = Lrama::Parser.new(<<~GRAMMAR, "implicit_literal.y").parse
        %define lr.type pslr
        %token-pattern ID /[a-z]+/
        %%
        start: ID ';' ;
      GRAMMAR
      grammar.prepare
      grammar.validate!

      grammar.synthesize_implicit_literal_token_patterns!

      literal_pattern = grammar.token_patterns.find {|pattern| pattern.name == "';'" }
      expect(literal_pattern).not_to be_nil
      expect(Lrama::ScannerFSA.new(grammar.token_patterns).scan(";").map {|result| result[:token].name }).to include("';'")
    end

    it "escapes regex metacharacters in character literal patterns" do
      grammar = Lrama::Parser.new(<<~GRAMMAR, "implicit_escape.y").parse
        %define lr.type pslr
        %token-pattern ID /[a-z]+/
        %%
        start
          : ID '/'
          | ID '['
          | ID ']'
          | ID '+'
          ;
      GRAMMAR
      grammar.prepare
      grammar.validate!

      grammar.synthesize_implicit_literal_token_patterns!

      slash = grammar.token_patterns.find {|p| p.name == "'/'" }
      lbracket = grammar.token_patterns.find {|p| p.name == "'['" }
      rbracket = grammar.token_patterns.find {|p| p.name == "']'" }
      plus = grammar.token_patterns.find {|p| p.name == "'+'" }

      expect(slash).not_to be_nil
      expect(slash.regex_pattern).to eq("\\/")
      expect(lbracket).not_to be_nil
      expect(lbracket.regex_pattern).to eq("\\[")
      expect(rbracket).not_to be_nil
      expect(rbracket.regex_pattern).to eq("\\]")
      expect(plus).not_to be_nil
      expect(plus.regex_pattern).to eq("\\+")
    end

    it "handles backslash and control character literals" do
      grammar = Lrama::Parser.new(<<~GRAMMAR, "implicit_ctrl.y").parse
        %define lr.type pslr
        %token-pattern ID /[a-z]+/
        %%
        start
          : ID '\\\\'
          | ID '\\n'
          | ID '\\t'
          ;
      GRAMMAR
      grammar.prepare
      grammar.validate!

      grammar.synthesize_implicit_literal_token_patterns!

      backslash = grammar.token_patterns.find {|p| p.name == "'\\\\'" }
      newline = grammar.token_patterns.find {|p| p.name == "'\\n'" }
      tab = grammar.token_patterns.find {|p| p.name == "'\\t'" }

      expect(backslash).not_to be_nil
      expect(backslash.regex_pattern).to eq("\\\\")
      expect(newline).not_to be_nil
      expect(newline.regex_pattern).to eq("\\n")
      expect(tab).not_to be_nil
      expect(tab.regex_pattern).to eq("\\t")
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
