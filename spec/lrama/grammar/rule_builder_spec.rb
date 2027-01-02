# frozen_string_literal: true

RSpec.describe Lrama::Grammar::RuleBuilder do
  def symbol_node(token)
    Lrama::Grammar::Node::RuleRhs::Symbol.new(token: token, location: token.location)
  end

  def action_node(token)
    Lrama::Grammar::Node::RuleRhs::Action.new(code: token, location: token.location)
  end

  let(:rule_counter) { Lrama::Grammar::Counter.new(1) }
  let(:midrule_action_counter) { Lrama::Grammar::Counter.new(1) }
  let(:rule_builder) { Lrama::Grammar::RuleBuilder.new(rule_counter, midrule_action_counter, Lrama::Grammar::Parameterized::Resolver.new) }
  let(:path) { "parse.y" }

  describe "#add_rhs" do
    describe "@line" do
      let(:location) { Lrama::Lexer::Location.new(grammar_file: Lrama::Lexer::GrammarFile.new(path, ""), first_line: 1, first_column: 0, last_line: 1, last_column: 4) }
      let(:token) { Lrama::Lexer::Token::Ident.new(s_value: "class", location: location) }

      context "@line is nil" do
        it "sets rhs.line to @line" do
          # Assertion
          expect(rule_builder.line).to be nil

          rule_builder.add_rhs(symbol_node(token))
          expect(rule_builder.line).to eq 1
        end
      end

      context "@line is not nil" do
        it "doesn't change @line" do
          rule_builder.line = 0
          # Assertion
          expect(rule_builder.line).to eq 0

          rule_builder.add_rhs(symbol_node(token))
          expect(rule_builder.line).to eq 0
        end
      end
    end
  end

  describe "#freeze_rhs" do
    let(:location) { Lrama::Lexer::Location.new(grammar_file: Lrama::Lexer::GrammarFile.new(path, ""), first_line: 1, first_column: 0, last_line: 1, last_column: 4) }
    let(:token) { Lrama::Lexer::Token::Ident.new(s_value: "class", location: location) }

    it "can not add rhs after #freeze_rhs is called" do
      rule_builder.add_rhs(symbol_node(token))
      rule_builder.send(:freeze_rhs)
      expect { rule_builder.add_rhs(symbol_node(token)) }.to raise_error(FrozenError)
    end
  end

  describe "#complete_input" do
    let(:location) { Lrama::Lexer::Location.new(grammar_file: Lrama::Lexer::GrammarFile.new(path, ""), first_line: 1, first_column: 0, last_line: 1, last_column: 4) }
    let(:token) { Lrama::Lexer::Token::UserCode.new(s_value: "code", location: location) }
    let(:action) { action_node(token) }
    let(:sym_id) { Lrama::Grammar::Symbol::Id.new(name: "tPLUS", kind: :ident) }
    let(:sym) { Lrama::Grammar::Symbol.new(id: sym_id, term: true) }

    it "extracts a trailing action from rhs" do
      rule_builder.add_rhs(action)
      rule_builder.complete_input

      expect(rule_builder.rhs).to eq([])
      expect(rule_builder.action).to equal(action)
    end

    it "extracts an action before trailing %prec from rhs" do
      rule_builder.add_rhs(action)
      rule_builder.precedence_sym = sym
      rule_builder.complete_input

      expect(rule_builder.rhs).to eq([])
      expect(rule_builder.action).to equal(action)
      expect(rule_builder.precedence_sym).to equal(sym)
    end

    it "extracts an action after %prec from rhs" do
      rule_builder.precedence_sym = sym
      rule_builder.add_rhs(action)
      rule_builder.complete_input

      expect(rule_builder.rhs).to eq([])
      expect(rule_builder.action).to equal(action)
    end
  end

  describe "references in inline actions" do
    let(:source) do
      <<~GRAMMAR
        %token NUM
        %rule %inline op : NUM[n] { $op = $n; } ;
        %%
        expr : op[left] NUM[right] { $expr = $left + $right; } ;
      GRAMMAR
    end

    def prepare(source)
      grammar = Lrama::Parser.new(source, "inline.y").parse
      grammar.prepare
      grammar.rules.last.token_code.s_value
    end

    it "resolves names in each action before combining their scopes" do
      positional = <<~GRAMMAR
        %token NUM
        %rule %inline op : NUM { $$ = $1; } ;
        %%
        expr : op NUM { $$ = $1 + $2; } ;
      GRAMMAR
      expect(prepare(source)).to eq(prepare(positional))
    end

    it "reports a missing outer reference at its original column" do
      invalid = source.sub('$right', '$missing')
      column = invalid.lines[3].index('$missing')
      expect { prepare(invalid) }.to raise_error(/inline\.y:4:#{column}: Referring symbol `missing` is not found/)
    end

    it "reports a missing inline reference at its declaration" do
      invalid = source.sub('$n;', '$unknown;')
      column = invalid.lines[1].index('$unknown')
      expect { prepare(invalid) }.to raise_error(/inline\.y:2:#{column}: Referring symbol `unknown` is not found/)
    end
  end

  describe "#preprocess_references" do
    context "variables refer to correct name and correct position" do
      let(:location) { Lrama::Lexer::Location.new(grammar_file: Lrama::Lexer::GrammarFile.new(path, ""), first_line: 1, first_column: 0, last_line: 1, last_column: 4) }
      let(:token_1) { Lrama::Lexer::Token::Ident.new(s_value: "class", location: location) }
      let(:token_2) { Lrama::Lexer::Token::Ident.new(s_value: "keyword_class", location: location) }
      let(:token_3) { Lrama::Lexer::Token::Ident.new(s_value: "tSTRING", location: location) }
      let(:token_4) { Lrama::Lexer::Token::Ident.new(s_value: "keyword_end", location: location) }
      let(:token_5) { Lrama::Lexer::Token::UserCode.new(s_value: "$class = $1 + $keyword_end; @class = @1 + @keyword_end;", location: location) }

      it "resolves index of references and fills its value with index" do
        # class : keyword_class tSTRING keyword_end { $class = $1 + $keyword_end; @class = @1 + @keyword_end; }
        rule_builder.lhs = Lrama::Grammar::Symbol::Id.from_token(token_1)
        rule_builder.lhs_location = token_1.location
        rule_builder.add_rhs(symbol_node(token_2))
        rule_builder.add_rhs(symbol_node(token_3))
        rule_builder.add_rhs(symbol_node(token_4))
        rule_builder.add_rhs(action_node(token_5))
        rule_builder.complete_input

        rule_builder.send(:preprocess_references)

        expect(token_5.references.count).to eq 6
        expect(token_5.references[0].type).to eq :dollar
        expect(token_5.references[0].name).to eq '$'
        expect(token_5.references[0].index).to eq nil

        expect(token_5.references[1].type).to eq :dollar
        expect(token_5.references[1].name).to eq nil
        expect(token_5.references[1].index).to eq 1

        expect(token_5.references[2].type).to eq :dollar
        expect(token_5.references[2].name).to eq 'keyword_end'
        expect(token_5.references[2].index).to eq 3

        expect(token_5.references[3].type).to eq :at
        expect(token_5.references[3].name).to eq '$'
        expect(token_5.references[3].index).to eq nil

        expect(token_5.references[4].type).to eq :at
        expect(token_5.references[4].name).to eq nil
        expect(token_5.references[4].index).to eq 1

        expect(token_5.references[5].type).to eq :at
        expect(token_5.references[5].name).to eq 'keyword_end'
        expect(token_5.references[5].index).to eq 3
      end
    end

    context "variables in mid action rule refer to correct name and correct position" do
      let(:location) { Lrama::Lexer::Location.new(grammar_file: Lrama::Lexer::GrammarFile.new(path, ""), first_line: 1, first_column: 0, last_line: 1, last_column: 4) }
      let(:token_1) { Lrama::Lexer::Token::Ident.new(s_value: "class", location: location) }
      let(:token_2) { Lrama::Lexer::Token::Ident.new(s_value: "keyword_class", location: location) }
      let(:token_3) { Lrama::Lexer::Token::Ident.new(s_value: "tSTRING", location: location) }
      let(:token_4) { Lrama::Lexer::Token::UserCode.new(s_value: "$$ = $keyword_class + $2; @$ = @keyword_class + @2;", location: location) }
      let(:token_5) { Lrama::Lexer::Token::Ident.new(s_value: "keyword_end", location: location) }

      it "raises error" do
        # class : keyword_class tSTRING { $$ = $keyword_class + $2; @$ = @keyword_class + @2; } keyword_end
        rule_builder.lhs = Lrama::Grammar::Symbol::Id.from_token(token_1)
        rule_builder.lhs_location = token_1.location
        rule_builder.add_rhs(symbol_node(token_2))
        rule_builder.add_rhs(symbol_node(token_3))
        rule_builder.add_rhs(action_node(token_4))
        rule_builder.add_rhs(symbol_node(token_5))
        rule_builder.complete_input

        rule_builder.send(:preprocess_references)

        expect(token_4.references.count).to eq 6
        expect(token_4.references[0].type).to eq :dollar
        expect(token_4.references[0].name).to eq '$'
        expect(token_4.references[0].index).to eq nil

        expect(token_4.references[1].type).to eq :dollar
        expect(token_4.references[1].name).to eq 'keyword_class'
        expect(token_4.references[1].index).to eq 1

        expect(token_4.references[2].type).to eq :dollar
        expect(token_4.references[2].name).to eq nil
        expect(token_4.references[2].index).to eq 2

        expect(token_4.references[3].type).to eq :at
        expect(token_4.references[3].name).to eq '$'
        expect(token_4.references[3].index).to eq nil

        expect(token_4.references[4].type).to eq :at
        expect(token_4.references[4].name).to eq 'keyword_class'
        expect(token_4.references[4].index).to eq 1

        expect(token_4.references[5].type).to eq :at
        expect(token_4.references[5].name).to eq nil
        expect(token_4.references[5].index).to eq 2
      end
    end

    context "variables refer to wrong position" do
      let(:text) { "class : keyword_class tSTRING keyword_end { $class = $10; }" }
      let(:grammar_file) { Lrama::Lexer::GrammarFile.new(path, text) }
      let(:location_1) { Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 0, last_line: 1, last_column: 5) }
      let(:location_2) { Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 8, last_line: 1, last_column: 21) }
      let(:location_3) { Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 22, last_line: 1, last_column: 29) }
      let(:location_4) { Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 30, last_line: 1, last_column: 41) }
      let(:location_5) { Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 43, last_line: 1, last_column: 58) }

      let(:token_1) { Lrama::Lexer::Token::Ident.new(s_value: "class", location: location_1) }
      let(:token_2) { Lrama::Lexer::Token::Ident.new(s_value: "keyword_class", location: location_2) }
      let(:token_3) { Lrama::Lexer::Token::Ident.new(s_value: "tSTRING", location: location_3) }
      let(:token_4) { Lrama::Lexer::Token::Ident.new(s_value: "keyword_end", location: location_4) }
      let(:token_5) { Lrama::Lexer::Token::UserCode.new(s_value: " $class = $10; ", location: location_5) }

      it "raises error" do
        rule_builder.lhs = Lrama::Grammar::Symbol::Id.from_token(token_1)
        rule_builder.lhs_location = token_1.location
        rule_builder.add_rhs(symbol_node(token_2))
        rule_builder.add_rhs(symbol_node(token_3))
        rule_builder.add_rhs(symbol_node(token_4))
        rule_builder.add_rhs(action_node(token_5))
        rule_builder.complete_input

        expected = <<~TEXT
          parse.y:1:53: Can not refer following component. 10 >= 4.
             1 | class : keyword_class tSTRING keyword_end { $class = $10; }
               |                                                      ^~~
        TEXT

        expect { rule_builder.send(:preprocess_references) }.to raise_error(expected)
      end
    end

    context "variables in mid action rule refer to following component" do
      let(:text) { "class : keyword_class { $3; } tSTRING keyword_end { $class = $1; }" }
      let(:grammar_file) { Lrama::Lexer::GrammarFile.new(path, text) }
      let(:location_1) { Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 0, last_line: 1, last_column: 5) }
      let(:location_2) { Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 8, last_line: 1, last_column: 21) }
      let(:location_3) { Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 23, last_line: 1, last_column: 28) }
      let(:location_4) { Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 30, last_line: 1, last_column: 37) }
      let(:location_5) { Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 38, last_line: 1, last_column: 49) }
      let(:location_6) { Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 51, last_line: 1, last_column: 65) }
      let(:token_1) { Lrama::Lexer::Token::Ident.new(s_value: "class", location: location_1) }
      let(:token_2) { Lrama::Lexer::Token::Ident.new(s_value: "keyword_class", location: location_2) }
      let(:token_3) { Lrama::Lexer::Token::UserCode.new(s_value: " $3; ", location: location_3) }
      let(:token_4) { Lrama::Lexer::Token::Ident.new(s_value: "tSTRING", location: location_4) }
      let(:token_5) { Lrama::Lexer::Token::Ident.new(s_value: "keyword_end", location: location_5) }
      let(:token_6) { Lrama::Lexer::Token::UserCode.new(s_value: " $class = $1; ", location: location_6) }

      it "raises error" do
        rule_builder.lhs = Lrama::Grammar::Symbol::Id.from_token(token_1)
        rule_builder.lhs_location = token_1.location
        rule_builder.add_rhs(symbol_node(token_2))
        rule_builder.add_rhs(action_node(token_3))
        rule_builder.add_rhs(symbol_node(token_4))
        rule_builder.add_rhs(symbol_node(token_5))
        rule_builder.add_rhs(action_node(token_6))
        rule_builder.complete_input

        expected = <<~TEXT
          parse.y:1:24: Can not refer following component. 3 >= 2.
             1 | class : keyword_class { $3; } tSTRING keyword_end { $class = $1; }
               |                         ^~
        TEXT

        expect { rule_builder.send(:preprocess_references) }.to raise_error(expected)
      end
    end

    context "location variables in mid action rule refer to following component" do
      let(:text) { "class : keyword_class { @3; } tSTRING keyword_end { $class = $1; }" }
      let(:grammar_file) { Lrama::Lexer::GrammarFile.new(path, text) }
      let(:location_1) { Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 0, last_line: 1, last_column: 5) }
      let(:location_2) { Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 8, last_line: 1, last_column: 21) }
      let(:location_3) { Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 23, last_line: 1, last_column: 28) }
      let(:location_4) { Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 30, last_line: 1, last_column: 37) }
      let(:location_5) { Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 38, last_line: 1, last_column: 49) }
      let(:location_6) { Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 51, last_line: 1, last_column: 65) }
      let(:token_1) { Lrama::Lexer::Token::Ident.new(s_value: "class", location: location_1) }
      let(:token_2) { Lrama::Lexer::Token::Ident.new(s_value: "keyword_class", location: location_2) }
      let(:token_3) { Lrama::Lexer::Token::UserCode.new(s_value: " @3; ", location: location_3) }
      let(:token_4) { Lrama::Lexer::Token::Ident.new(s_value: "tSTRING", location: location_4) }
      let(:token_5) { Lrama::Lexer::Token::Ident.new(s_value: "keyword_end", location: location_5) }
      let(:token_6) { Lrama::Lexer::Token::UserCode.new(s_value: " $class = $1; ", location: location_6) }

      it "raises error" do
        rule_builder.lhs = Lrama::Grammar::Symbol::Id.from_token(token_1)
        rule_builder.lhs_location = token_1.location
        rule_builder.add_rhs(symbol_node(token_2))
        rule_builder.add_rhs(action_node(token_3))
        rule_builder.add_rhs(symbol_node(token_4))
        rule_builder.add_rhs(symbol_node(token_5))
        rule_builder.add_rhs(action_node(token_6))
        rule_builder.complete_input

        expected = <<~TEXT
          parse.y:1:24: Can not refer following component. 3 >= 2.
             1 | class : keyword_class { @3; } tSTRING keyword_end { $class = $1; }
               |                         ^~
        TEXT

        expect { rule_builder.send(:preprocess_references) }.to raise_error(expected)
      end
    end

    context "variables refer with wrong name" do
      let(:text) { "class : keyword_class tSTRING keyword_end { $classes = $1; }" }
      let(:grammar_file) { Lrama::Lexer::GrammarFile.new(path, text) }
      let(:location_1) { Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 0, last_line: 1, last_column: 5) }
      let(:location_2) { Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 8, last_line: 1, last_column: 21) }
      let(:location_3) { Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 22, last_line: 1, last_column: 29) }
      let(:location_4) { Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 30, last_line: 1, last_column: 41) }
      let(:location_5) { Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 43, last_line: 1, last_column: 59) }
      let(:token_1) { Lrama::Lexer::Token::Ident.new(s_value: "class", location: location_1) }
      let(:token_2) { Lrama::Lexer::Token::Ident.new(s_value: "keyword_class", location: location_2) }
      let(:token_3) { Lrama::Lexer::Token::Ident.new(s_value: "tSTRING", location: location_3) }
      let(:token_4) { Lrama::Lexer::Token::Ident.new(s_value: "keyword_end", location: location_4) }
      let(:token_5) { Lrama::Lexer::Token::UserCode.new(s_value: " $classes = $1; ", location: location_5) }

      it "raises error" do
        rule_builder.lhs = Lrama::Grammar::Symbol::Id.from_token(token_1)
        rule_builder.lhs_location = token_1.location
        rule_builder.add_rhs(symbol_node(token_2))
        rule_builder.add_rhs(symbol_node(token_3))
        rule_builder.add_rhs(symbol_node(token_4))
        rule_builder.add_rhs(action_node(token_5))
        rule_builder.complete_input

        expected = <<~TEXT
          parse.y:1:44: Referring symbol `classes` is not found.
             1 | class : keyword_class tSTRING keyword_end { $classes = $1; }
               |                                             ^~~~~~~~
        TEXT

        expect { rule_builder.send(:preprocess_references) }.to raise_error(expected)
      end
    end

    context "component name is duplicated" do
      context "components in RHS are duplicated" do
        let(:y) do
          <<~GRAMMAR
            %token keyword_class
            %token tSTRING
            %token keyword_end

            %%

            program: class
                   ;

            class: keyword_class tSTRING tSTRING keyword_end { $class = $tSTRING; }
                 ;

          GRAMMAR
        end

        it "raises error" do
          expected = <<~TEXT
            parse.y:10:60: Referring symbol `tSTRING` is duplicated.
              10 | class: keyword_class tSTRING tSTRING keyword_end { $class = $tSTRING; }
                 |                                                             ^~~~~~~~
          TEXT
          expect {
            grammar = Lrama::Parser.new(y, "parse.y").parse
            grammar.prepare
            grammar.validate!
          }.to raise_error(expected)
        end
      end

      context "components in LHS and RHS are duplicated" do
        let(:y) do
          <<~GRAMMAR
            %token keyword_class
            %token tSTRING
            %token keyword_end

            %%

            program: class
                   ;

            class: class tSTRING keyword_end { $class = $tSTRING; }
                 ;

          GRAMMAR
        end

        it "raises error" do
          expected = <<~TEXT
            parse.y:10:35: Referring symbol `class` is duplicated.
              10 | class: class tSTRING keyword_end { $class = $tSTRING; }
                 |                                    ^~~~~~
          TEXT
          expect {
            grammar = Lrama::Parser.new(y, "parse.y").parse
            grammar.prepare
            grammar.validate!
          }.to raise_error(expected)
        end
      end

      context "components in LHS and RHS are duplicated by alias name" do
        let(:y) do
          <<~GRAMMAR
            %token keyword_class
            %token tSTRING
            %token keyword_end

            %%

            program: klass
                   ;

            klass[class]: class tSTRING keyword_end { $class = $tSTRING; }
                        ;

          GRAMMAR
        end

        it "raises error" do
          expected = <<~TEXT
            parse.y:10:42: Referring symbol `class` is duplicated.
              10 | klass[class]: class tSTRING keyword_end { $class = $tSTRING; }
                 |                                           ^~~~~~
          TEXT
          expect {
            grammar = Lrama::Parser.new(y, "parse.y").parse
            grammar.prepare
            grammar.validate!
          }.to raise_error(expected)
        end
      end

      context "components in LHS and RHS are duplicated by alias name" do
        let(:y) do
          <<~GRAMMAR
            %token keyword_class
            %token tSTRING
            %token keyword_end

            %%

            program: klass
                   ;

            klass[class]: Klass[class] tSTRING keyword_end { $class = $tSTRING; }
                        ;

          GRAMMAR
        end

        it "raises error" do
          expected = <<~TEXT
            parse.y:10:49: Referring symbol `class` is duplicated.
              10 | klass[class]: Klass[class] tSTRING keyword_end { $class = $tSTRING; }
                 |                                                  ^~~~~~
          TEXT
          expect {
            grammar = Lrama::Parser.new(y, "parse.y").parse
            grammar.prepare
            grammar.validate!
          }.to raise_error(expected)
        end
      end
    end
  end

  describe "#midrule_action_rules" do
    let(:location) { Lrama::Lexer::Location.new(grammar_file: Lrama::Lexer::GrammarFile.new(path, ""), first_line: 1, first_column: 0, last_line: 1, last_column: 4) }
    let(:token_1) { Lrama::Lexer::Token::Ident.new(s_value: "class", location: location) }
    let(:token_2) { Lrama::Lexer::Token::Ident.new(s_value: "keyword_class", location: location) }
    let(:token_3) { Lrama::Lexer::Token::UserCode.new(s_value: "$1", location: location) }
    let(:token_4) { Lrama::Lexer::Token::Ident.new(s_value: "tSTRING", location: location) }
    let(:token_5) { Lrama::Lexer::Token::UserCode.new(s_value: "$2 + $3", location: location) }
    let(:token_6) { Lrama::Lexer::Token::Ident.new(s_value: "keyword_end", location: location) }
    let(:token_7) { Lrama::Lexer::Token::UserCode.new(s_value: "$class = $1 + $keyword_end", location: location) }

    it "builds rules from midrule actions" do
      # class : keyword_class { $1 } tSTRING { $2 + $3 } keyword_end { $class = $1 + $keyword_end }
      rule_builder.lhs = Lrama::Grammar::Symbol::Id.from_token(token_1)
      rule_builder.lhs_location = token_1.location
      rule_builder.add_rhs(symbol_node(token_2))
      rule_builder.add_rhs(action_node(token_3))
      rule_builder.add_rhs(symbol_node(token_4))
      rule_builder.add_rhs(action_node(token_5))
      rule_builder.add_rhs(symbol_node(token_6))
      rule_builder.add_rhs(action_node(token_7))
      rule_builder.complete_input
      rule_builder.setup_rules

      rules = rule_builder.rules
      midrule_1 = rules.find {|rule| rule._lhs.name == "@1"}
      midrule_2 = rules.find {|rule| rule._lhs.name == "$@2"}
      rule = rules.find {|rule| rule._lhs.name == "class"}

      expect(rules.count).to eq 3
      expect(midrule_1._lhs.name).to eq '@1'
      expect(midrule_1.token_code.s_value).to eq '$1'
      expect(midrule_1.original_rule).to eq rule
      expect(midrule_2._lhs.name).to eq '$@2'
      expect(midrule_2.token_code.s_value).to eq '$2 + $3'
      expect(midrule_2.original_rule).to eq rule
    end
  end

  describe "@replaced_rhs" do
    let(:location) { Lrama::Lexer::Location.new(grammar_file: Lrama::Lexer::GrammarFile.new(path, ""), first_line: 1, first_column: 0, last_line: 1, last_column: 4) }
    let(:token_1) { Lrama::Lexer::Token::Ident.new(s_value: "class", location: location) }
    let(:token_2) { Lrama::Lexer::Token::Ident.new(s_value: "keyword_class", location: location) }
    let(:token_3) { Lrama::Lexer::Token::UserCode.new(s_value: "$1", location: location) }
    let(:token_4) { Lrama::Lexer::Token::Ident.new(s_value: "tSTRING", location: location) }
    let(:token_5) { Lrama::Lexer::Token::UserCode.new(s_value: "$2 + $3", location: location) }
    let(:token_6) { Lrama::Lexer::Token::Ident.new(s_value: "keyword_end", location: location) }
    let(:token_7) { Lrama::Lexer::Token::UserCode.new(s_value: "$class = $1 + $keyword_end", location: location) }

    it "is a symbol ID list whose user codes are replaced with @n symbols" do
      # class : keyword_class { $1 } tSTRING { $2 + $3 } keyword_end { $class = $1 + $keyword_end }
      rule_builder.lhs = Lrama::Grammar::Symbol::Id.from_token(token_1)
      rule_builder.lhs_location = token_1.location
      rule_builder.add_rhs(symbol_node(token_2))
      rule_builder.add_rhs(action_node(token_3))
      rule_builder.add_rhs(symbol_node(token_4))
      rule_builder.add_rhs(action_node(token_5))
      rule_builder.add_rhs(symbol_node(token_6))
      rule_builder.add_rhs(action_node(token_7))
      rule_builder.complete_input
      rule_builder.setup_rules

      symbols = rule_builder.instance_variable_get(:@replaced_rhs)

      expect(symbols.map(&:name)).to eq %w[keyword_class @1 tSTRING $@2 keyword_end]
    end
  end
end
