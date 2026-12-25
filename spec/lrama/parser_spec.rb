# frozen_string_literal: true

require "tempfile"
require "timeout"

RSpec.describe Lrama::Parser do
  T ||= Lrama::Lexer::Token
  Type = Lrama::Grammar::Type
  Sym = Lrama::Grammar::Symbol
  Precedence = Lrama::Grammar::Precedence
  Rule = Lrama::Grammar::Rule
  Printer = Lrama::Grammar::Printer
  Code = Lrama::Grammar::Code

  def rule_builder_rhs_values(builder)
    builder.rhs.map do |node|
      case node
      when Lrama::Grammar::Node::RuleRhs::Symbol
        node.token
      when Lrama::Grammar::Node::RuleRhs::Action
        node.code
      else
        node
      end
    end + [builder.precedence_sym, builder.action&.code].compact
  end

  let(:header) do
    <<~HEADER
      %{
      // Prologue
      %}
      
      %union {
          int i;
          long l;
          char *str;
      }
      
      %token EOI 0 "EOI"
      %token <i> keyword_class
      %token <l> tNUMBER
      %token <str> tSTRING
      %token <i> keyword_end "end"
      %token tPLUS  "+"
      %token tMINUS "-"
      %token tEQ    "="
      %token tEQEQ  "=="
      
      %type <i> class /* comment for class */
      
      %nonassoc tEQEQ
      %left  tPLUS tMINUS
      %right tEQ
      
    HEADER
  end

  describe "#initialize" do
    context 'when debug is true and define is not include `parse.trace`' do
      context 'with define is not specified' do
        it '@yydebug is true' do
          parser = Lrama::Parser.new("", "", true)
          yydebug = parser.instance_variable_get(:@yydebug)
          expect(yydebug).to be_truthy
        end
      end

      context 'with define is specified' do
        context 'with `api.pure`' do
          it '@yydebug is true' do
            parser = Lrama::Parser.new("", "", true, false, {'api.pure' => nil})
            yydebug = parser.instance_variable_get(:@yydebug)
            expect(yydebug).to be_truthy
          end
        end

        context 'with `parse.trace`' do
          it '@yydebug is true' do
            parser = Lrama::Parser.new("", "", true, false, {'parse.trace' => nil})
            yydebug = parser.instance_variable_get(:@yydebug)
            expect(yydebug).to be_truthy
          end
        end
      end
    end

    context 'when debug is false and define is not include `parse.trace`' do
      context 'with define is not specified' do
        it '@yydebug is false' do
          parser = Lrama::Parser.new("", "", false)
          yydebug = parser.instance_variable_get(:@yydebug)
          expect(yydebug).to be_falsey
        end
      end

      context 'with define is specified' do
        context 'with `api.pure`' do
          it '@yydebug is false' do
            parser = Lrama::Parser.new("", "", false, false, {'api.pure' => nil})
            yydebug = parser.instance_variable_get(:@yydebug)
            expect(yydebug).to be_falsey
          end
        end

        context 'with `parse.trace`' do
          it '@yydebug is true' do
            parser = Lrama::Parser.new("", "", false, false, {'parse.trace' => nil})
            yydebug = parser.instance_variable_get(:@yydebug)
            expect(yydebug).to be_truthy
          end
        end
      end
    end

    context 'when locations is true' do
      it '@locations is true' do
        parser = Lrama::Parser.new("", "", false, true)
        locations = parser.instance_variable_get(:@locations)
        expect(locations).to be_truthy
      end
    end

    context 'when locations is false' do
      it '@locations is false' do
        parser = Lrama::Parser.new("", "", false, false)
        locations = parser.instance_variable_get(:@locations)
        expect(locations).to be_falsey
      end
    end
  end

  describe '#parse' do
    it 'resolves an escaped string alias to its declared token' do
      y = <<~'GRAMMAR'
        %token QUOTE "\""
        %%
        start: "\"";
      GRAMMAR
      grammar = Lrama::Parser.new(y, "alias.y").parse
      grammar.prepare
      grammar.validate!

      quote = grammar.find_symbol_by_s_value!("QUOTE")
      expect(quote.alias_name).to eq(%q("\""))
      expect(grammar.rules.last.rhs).to eq([quote])
    end

    {
      %q('a') => 97, %q('"') => 34, %q('\\\\') => 92,
      %q('\'') => 39, %q('\"') => 34, %q('\?') => 63,
      %q('\a') => 7, %q('\b') => 8, %q('\t') => 9, %q('\n') => 10,
      %q('\v') => 11, %q('\f') => 12, %q('\r') => 13,
      %q('\1') => 1, %q('\12') => 10, %q('\13') => 11,
      %q('\101') => 65, %q('\377') => 255,
      %q('\x41') => 65, %q('\x0041') => 65, %q('\xff') => 255,
      %q('\u0041') => 65, %q('\U000000FF') => 255,
    }.each do |literal, code|
      it "assigns character code #{code} to #{literal.inspect}" do
        grammar = Lrama::Parser.new("%token #{literal}\n%%\nstart: #{literal};\n", "character.y").parse
        grammar.prepare
        grammar.validate!

        token = grammar.find_symbol_by_s_value!(literal)
        expect(token.token_id).to eq(code)
        expect(grammar.rules.last.rhs).to eq([token])
      end
    end

    it 'preserves an explicit token number for an escaped character' do
      grammar = Lrama::Parser.new("%token '\\x41' 300\n%%\nstart: '\\x41';\n", "character.y").parse
      grammar.prepare
      grammar.validate!

      expect(grammar.find_symbol_by_s_value!(%q('\x41')).token_id).to eq(300)
    end

    [%q('A'), %q('\101'), %q('\x41')].each do |literal|
      it "rejects an explicit token code that conflicts with #{literal.inspect}" do
        grammar = Lrama::Parser.new("%token A 65\n%%\nstart: #{literal};\n", "character.y").parse

        expect { grammar.prepare }.to raise_error("code 65 reassigned to token #{literal}")
      end
    end

    ["%token 'A'\n%token A 65", "%token A 65\n%token 'A'"].each do |declarations|
      it "rejects conflicting character token codes with #{declarations.inspect}" do
        grammar = Lrama::Parser.new("#{declarations}\n%%\nstart: A 'A';\n", "character.y").parse

        expect { grammar.prepare }.to raise_error("code 65 reassigned to token 'A'")
      end
    end

    ["", "%token 'A' 65\n"].each do |declaration|
      it "accepts equivalent character spellings with #{declaration.inspect}" do
        literals = [%q('\101'), %q('A'), %q('\x41'), %q('?'), %q('\?')]
        grammar = Lrama::Parser.new("#{declaration}%%\nstart: #{literals.join(' ')};\n", "character.y").parse
        grammar.prepare
        grammar.validate!

        rhs = grammar.rules.last.rhs
        expect(rhs.map(&:token_id)).to eq([65, 65, 65, 63, 63])
        expect(rhs.uniq.map(&:token_id)).to eq([65, 63])
      end
    end

    it 'accepts an explicit token code distinct from a character code' do
      grammar = Lrama::Parser.new("%token A 65\n%%\nstart: A 'B';\n", "character.y").parse
      grammar.prepare
      grammar.validate!

      expect(grammar.rules.last.rhs.map(&:token_id)).to eq([65, 66])
    end

    describe 'rejects a non-ASCII character literal' do
      it 'at its source location' do
        y = "%%\nstart: '🦙';\n"

        expect { Lrama::Parser.new(y, "character.y").parse }
          .to raise_error(ParseError, /character\.y:2:7: Invalid character: `'🦙'`\. Only ASCII characters are allowed\./)
      end

      it 'in a token declaration' do
        y = "%token '🦙'\n%%\nstart: 'a';\n"

        expect { Lrama::Parser.new(y, "character.y").parse }
          .to raise_error(ParseError, /character\.y:1:7: Invalid character: `'🦙'`\. Only ASCII characters are allowed\./)
      end

      it 'in a parameterized rule argument' do
        y = "%rule wrap(X): X;\n%%\nstart: wrap('🦙');\n"

        expect { Lrama::Parser.new(y, "character.y").parse }
          .to raise_error(ParseError, /character\.y:3:12: Invalid character: `'🦙'`\. Only ASCII characters are allowed\./)
      end
    end

    [%q('\0'), %q('\00'), %q('\000'), %q('\x00'), %q('\u0000'),
     %q('\400'), %q('\777'), %q('\x100'), %q('\U00000100')].each do |literal|
      it "rejects an out-of-range character code in #{literal.inspect}" do
        ["", "%token #{literal} 300\n"].each do |declaration|
          expect do
            grammar = Lrama::Parser.new("#{declaration}%%\nstart: #{literal};\n", "character.y").parse
            grammar.prepare
            grammar.validate!
          end.to raise_error(/Invalid character: .*Character code must be between 1 and 255/)
        end
      end
    end

    it 'uses %param for both lexer and parser parameters' do
      grammar = Lrama::Parser.new(<<~'GRAMMAR', "param.y").parse
        %param {struct context *ctx}
        %%
        start: ;
      GRAMMAR
      grammar.prepare
      grammar.validate!

      expect(grammar.lex_params).to eq(["struct context *ctx"])
      expect(grammar.parse_params).to eq(["struct context *ctx"])
    end

    it "no_union" do
      path = "common/no_union.y"
      y = File.read(fixture_path(path))
      grammar = Lrama::Parser.new(y, path).parse
      grammar.prepare
      grammar.validate!

      expect(grammar.union).to be_nil
      expect(grammar.nterms.sort_by(&:number)).to match_symbols([
        Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 0, nullable: false),
        Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 7, tag: nil, term: false, token_id: 1, nullable: false),
        Sym.new(id: Sym::Id.new(name: "expr", kind: :ident), alias_name: nil, number: 8, tag: nil, term: false, token_id: 2, nullable: false),
      ])
    end

    it "no_union_with_type" do
      path = "common/no_union_with_type.y"
      y = File.read(fixture_path(path))
      grammar = Lrama::Parser.new(y, path).parse
      grammar.prepare
      grammar.validate!

      expect(grammar.union).to be_nil
      expect(grammar.nterms.sort_by(&:number)).to match_symbols([
        Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 0, nullable: false),
        Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 7, tag: nil, term: false, token_id: 1, nullable: false),
        Sym.new(id: Sym::Id.new(name: "expr", kind: :ident), alias_name: nil, number: 8, tag: T::Tag.new(s_value: "<val>"), term: false, token_id: 2, nullable: false),
      ])
      expect(grammar.terms.find {|t| t.id.name == "NUMBER" }.tag).to eq(T::Tag.new(s_value: "<val>"))
    end

    it "basic" do
      path = "common/basic.y"
      y = File.read(fixture_path(path))
      grammar = Lrama::Parser.new(y, path).parse
      grammar.prepare
      grammar.validate!

      expect(grammar.union.code.s_value).to eq(<<-CODE.chomp)

    int i;
    long l;
    char *str;

      CODE

      expect(grammar.expect).to eq(0)
      expect(grammar.define).to eq({'api.prefix' => 'prefix', 'api.pure' => nil, 'parse.error' => 'verbose'})
      expect(grammar.printers).to eq([
        Printer.new(
          ident_or_tags: [T::Tag.new(s_value: "<int>")],
          token_code: T::UserCode.new(s_value: "\n    print_int();\n"),
          lineno: 16
        ),
        Printer.new(
          ident_or_tags: [T::Ident.new(s_value: "tNUMBER"), T::Ident.new(s_value: "tSTRING")],
          token_code: T::UserCode.new(s_value: "\n    print_token();\n"),
          lineno: 19
        ),
      ])
      expect(grammar.lex_params).to eq(["struct lex_params *p"])
      expect(grammar.parse_params).to eq(["struct parse_params *p"])
      expect(grammar.initial_action).to eq(Code::InitialActionCode.new(type: :initial_action, token_code: T::UserCode.new(s_value: "\n    initial_action_func(@$);\n")))
      expect(grammar.symbols.sort_by(&:number)).to match_symbols([
        Sym.new(id: Sym::Id.new(name: "EOI", kind: :ident),            alias_name: "\"EOI\"",                  number:  0, tag: nil,                                   term: true, token_id:   0, nullable: false, precedence: nil,                                            printer: nil),
        Sym.new(id: Sym::Id.new(name: "YYerror", kind: :ident),        alias_name: "error",                    number:  1, tag: nil,                                   term: true, token_id: 256, nullable: false, precedence: nil,                                            printer: nil),
        Sym.new(id: Sym::Id.new(name: "YYUNDEF", kind: :ident),        alias_name: "\"invalid token\"",        number:  2, tag: nil,                                   term: true, token_id: 257, nullable: false, precedence: nil,                                            printer: nil),
        Sym.new(id: Sym::Id.new(name: "'\\\\'", kind: :char),         alias_name: "\"backslash\"",            number:  3, tag: T::Tag.new(s_value: "<i>"),   term: true, token_id:  92, nullable: false, precedence: nil,                                            printer: nil),
        Sym.new(id: Sym::Id.new(name: "'\\13'", kind: :char),         alias_name: "\"escaped vertical tab\"", number:  4, tag: T::Tag.new(s_value: "<i>"),   term: true, token_id:  11, nullable: false, precedence: nil,                                            printer: nil),
        Sym.new(id: Sym::Id.new(name: "keyword_class", kind: :ident),  alias_name: nil,                        number:  5, tag: T::Tag.new(s_value: "<i>"),   term: true, token_id: 258, nullable: false, precedence: nil,                                            printer: nil),
        Sym.new(id: Sym::Id.new(name: "keyword_class2", kind: :ident), alias_name: nil,                        number:  6, tag: T::Tag.new(s_value: "<i>"),   term: true, token_id: 259, nullable: false, precedence: nil,                                            printer: nil),
        Sym.new(id: Sym::Id.new(name: "tNUMBER", kind: :ident),        alias_name: nil,                        number:  7, tag: T::Tag.new(s_value: "<l>"),   term: true, token_id: 260, nullable: false, precedence: nil,                                            printer: grammar.printers[1]),
        Sym.new(id: Sym::Id.new(name: "tSTRING", kind: :ident),        alias_name: nil,                        number:  8, tag: T::Tag.new(s_value: "<str>"), term: true, token_id: 261, nullable: false, precedence: nil,                                            printer: grammar.printers[1]),
        Sym.new(id: Sym::Id.new(name: "keyword_end", kind: :ident),    alias_name: "\"end\"",                  number:  9, tag: T::Tag.new(s_value: "<i>"),   term: true, token_id: 262, nullable: false, precedence: nil,                                            printer: nil),
        Sym.new(id: Sym::Id.new(name: "tPLUS", kind: :ident),          alias_name: "\"+\"",                    number: 10, tag: nil,                                   term: true, token_id: 263, nullable: false, precedence: Precedence.new(type: :left,     symbol: nil, precedence: 1, lineno: nil), printer: nil),
        Sym.new(id: Sym::Id.new(name: "tMINUS", kind: :ident),         alias_name: "\"-\"",                    number: 11, tag: nil,                                   term: true, token_id: 264, nullable: false, precedence: Precedence.new(type: :left,     symbol: nil, precedence: 1, lineno: nil), printer: nil),
        Sym.new(id: Sym::Id.new(name: "tEQ", kind: :ident),            alias_name: "\"=\"",                    number: 12, tag: nil,                                   term: true, token_id: 265, nullable: false, precedence: Precedence.new(type: :right,    symbol: nil, precedence: 2, lineno: nil), printer: nil),
        Sym.new(id: Sym::Id.new(name: "tEQEQ", kind: :ident),          alias_name: "\"==\"",                   number: 13, tag: nil,                                   term: true, token_id: 266, nullable: false, precedence: Precedence.new(type: :nonassoc, symbol: nil, precedence: 0, lineno: nil), printer: nil),
        Sym.new(id: Sym::Id.new(name: "'>'", kind: :char),            alias_name: nil,                        number: 14, tag: nil,                                   term: true, token_id:  62, nullable: false, precedence: Precedence.new(type: :left,     symbol: nil, precedence: 1, lineno: nil), printer: nil),
        Sym.new(id: Sym::Id.new(name: "'+'", kind: :char),            alias_name: nil,                        number: 15, tag: nil,                                   term: true, token_id:  43, nullable: false, precedence: nil,                                            printer: nil),
        Sym.new(id: Sym::Id.new(name: "'-'", kind: :char),            alias_name: nil,                        number: 16, tag: nil,                                   term: true, token_id:  45, nullable: false, precedence: nil,                                            printer: nil),
        Sym.new(id: Sym::Id.new(name: "'!'", kind: :char),            alias_name: nil,                        number: 17, tag: nil,                                   term: true, token_id:  33, nullable: false, precedence: nil,                                            printer: nil),
        Sym.new(id: Sym::Id.new(name: "'?'", kind: :char),            alias_name: nil,                        number: 18, tag: nil,                                   term: true, token_id:  63, nullable: false, precedence: nil,                                            printer: nil),

        Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident),   alias_name: nil, number: 19, tag: nil,                                 term: false, token_id:  0, nullable: false, precedence: nil, printer: nil),
        Sym.new(id: Sym::Id.new(name: "program", kind: :ident),   alias_name: nil, number: 20, tag: nil,                                 term: false, token_id:  1, nullable: false, precedence: nil, printer: nil),
        Sym.new(id: Sym::Id.new(name: "class", kind: :ident),     alias_name: nil, number: 21, tag: T::Tag.new(s_value: "<i>"), term: false, token_id:  2, nullable: false, precedence: nil, printer: nil),
        Sym.new(id: Sym::Id.new(name: "$@1", kind: :ident),       alias_name: nil, number: 22, tag: nil,                                 term: false, token_id:  3, nullable:  true, precedence: nil, printer: nil),
        Sym.new(id: Sym::Id.new(name: "$@2", kind: :ident),       alias_name: nil, number: 23, tag: nil,                                 term: false, token_id:  4, nullable:  true, precedence: nil, printer: nil),
        Sym.new(id: Sym::Id.new(name: "$@3", kind: :ident),       alias_name: nil, number: 24, tag: nil,                                 term: false, token_id:  5, nullable:  true, precedence: nil, printer: nil),
        Sym.new(id: Sym::Id.new(name: "$@4", kind: :ident),       alias_name: nil, number: 25, tag: nil,                                 term: false, token_id:  6, nullable:  true, precedence: nil, printer: nil),
        Sym.new(id: Sym::Id.new(name: "strings_1", kind: :ident), alias_name: nil, number: 26, tag: nil,                                 term: false, token_id:  7, nullable: false, precedence: nil, printer: nil),
        Sym.new(id: Sym::Id.new(name: "strings_2", kind: :ident), alias_name: nil, number: 27, tag: nil,                                 term: false, token_id:  8, nullable: false, precedence: nil, printer: nil),
        Sym.new(id: Sym::Id.new(name: "string_1", kind: :ident),  alias_name: nil, number: 28, tag: nil,                                 term: false, token_id:  9, nullable: false, precedence: nil, printer: nil),
        Sym.new(id: Sym::Id.new(name: "string_2", kind: :ident),  alias_name: nil, number: 29, tag: nil,                                 term: false, token_id: 10, nullable: false, precedence: nil, printer: nil),
        Sym.new(id: Sym::Id.new(name: "string", kind: :ident),    alias_name: nil, number: 30, tag: nil,                                 term: false, token_id: 11, nullable: false, precedence: nil, printer: nil),
        Sym.new(id: Sym::Id.new(name: "unused", kind: :ident),    alias_name: nil, number: 31, tag: nil,                                 term: false, token_id: 12, nullable: false, precedence: nil, printer: nil),
      ])
      id = Lrama::Grammar::Symbol::Id.new(name: "class", kind: :ident)
      expect(grammar.types).to eq([Type.new(id: id, tag: T::Tag.new(s_value: "<i>"))])
      _rules = grammar.rule_builders.map {|b| [b.lhs.name, rule_builder_rhs_values(b), b.line] }
      expect(_rules).to eq([
        [
          "program",
          [
            T::Ident.new(s_value: "class"),
          ],
          58,
        ],
        [
          "program",
          [
            T::Char.new(s_value: "'+'"),
            T::Ident.new(s_value: "strings_1"),
          ],
          59,
        ],
        [
          "program",
          [
            T::Char.new(s_value: "'-'"),
            T::Ident.new(s_value: "strings_2"),
          ],
          60,
        ],
        [
          "class",
          [
            T::Ident.new(s_value: "keyword_class"),
            T::Ident.new(s_value: "tSTRING"),
            T::Ident.new(s_value: "keyword_end"),
            grammar.find_symbol_by_s_value!("tPLUS"),
            T::UserCode.new(s_value: " code 1 "),
          ],
          63,
        ],
        [
          "class",
          [
            T::Ident.new(s_value: "keyword_class"),
            T::UserCode.new(s_value: " code 2 "),
            T::Ident.new(s_value: "tSTRING"),
            T::Char.new(s_value: "'!'"),
            T::Ident.new(s_value: "keyword_end"),
            T::UserCode.new(s_value: " code 3 "),
            grammar.find_symbol_by_s_value!("tEQ"),
          ],
          65,
        ],
        [
          "class",
          [
            T::Ident.new(s_value: "keyword_class"),
            T::UserCode.new(s_value: " code 4 "),
            T::Ident.new(s_value: "tSTRING"),
            T::Char.new(s_value: "'?'"),
            T::Ident.new(s_value: "keyword_end"),
            T::UserCode.new(s_value: " code 5 "),
            grammar.find_symbol_by_s_value!("'>'"),
          ],
          66,
        ],
        [
          "strings_1",
          [
            T::Ident.new(s_value: "string_1"),
          ],
          69,
        ],
        [
          "strings_2",
          [
            T::Ident.new(s_value: "string_1"),
          ],
          72,
        ],
        [
          "strings_2",
          [
            T::Ident.new(s_value: "string_2"),
          ],
          73,
        ],
        [
          "string_1",
          [
            T::Ident.new(s_value: "string"),
          ],
          76,
        ],
        [
          "string_2",
          [
            T::Ident.new(s_value: "string"),
            T::Char.new(s_value: "'+'"),
          ],
          79,
        ],
        [
          "string",
          [
            T::Ident.new(s_value: "tSTRING")
          ],
          82,
        ],
        [
          "unused",
          [
            T::Ident.new(s_value: "tNUMBER")
          ],
          85,
        ],
      ])
      expect(grammar.rules).to eq([
        Rule.new(
          id: 0,
          lhs: grammar.find_symbol_by_s_value!("$accept"),
          rhs: [
            grammar.find_symbol_by_s_value!("program"),
            grammar.find_symbol_by_s_value!("EOI"),
          ],
          token_code: nil,
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("EOI"),
          lineno: 58,
        ),
        Rule.new(
          id: 1,
          lhs: grammar.find_symbol_by_s_value!("program"),
          rhs: [
            grammar.find_symbol_by_s_value!("class"),
          ],
          token_code: nil,
          nullable: false,
          precedence_sym: nil,
          lineno: 58,
        ),
        Rule.new(
          id: 2,
          lhs: grammar.find_symbol_by_s_value!("program"),
          rhs: [
            grammar.find_symbol_by_s_value!("'+'"),
            grammar.find_symbol_by_s_value!("strings_1"),
          ],
          token_code: nil,
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("'+'"),
          lineno: 59,
        ),
        Rule.new(
          id: 3,
          lhs: grammar.find_symbol_by_s_value!("program"),
          rhs: [
            grammar.find_symbol_by_s_value!("'-'"),
            grammar.find_symbol_by_s_value!("strings_2"),
          ],
          token_code: nil,
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("'-'"),
          lineno: 60,
        ),
        Rule.new(
          id: 4,
          lhs: grammar.find_symbol_by_s_value!("class"),
          rhs: [
            grammar.find_symbol_by_s_value!("keyword_class"),
            grammar.find_symbol_by_s_value!("tSTRING"),
            grammar.find_symbol_by_s_value!("keyword_end"),
          ],
          token_code: T::UserCode.new(s_value: " code 1 "),
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("tPLUS"),
          lineno: 63,
        ),
        Rule.new(
          id: 5,
          lhs: grammar.find_symbol_by_s_value!("$@1"),
          rhs: [],
          token_code: T::UserCode.new(s_value: " code 2 "),
          position_in_original_rule_rhs: 1,
          nullable: true,
          precedence_sym: nil,
          lineno: 65,
        ),
        Rule.new(
          id: 6,
          lhs: grammar.find_symbol_by_s_value!("$@2"),
          rhs: [],
          token_code: T::UserCode.new(s_value: " code 3 "),
          position_in_original_rule_rhs: 5,
          nullable: true,
          precedence_sym: nil,
          lineno: 65,
        ),
        Rule.new(
          id: 7,
          lhs: grammar.find_symbol_by_s_value!("class"),
          rhs: [
            grammar.find_symbol_by_s_value!("keyword_class"),
            grammar.find_symbol_by_s_value!("$@1"),
            grammar.find_symbol_by_s_value!("tSTRING"),
            grammar.find_symbol_by_s_value!("'!'"),
            grammar.find_symbol_by_s_value!("keyword_end"),
            grammar.find_symbol_by_s_value!("$@2"),
          ],
          token_code: nil,
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("tEQ"),
          lineno: 65,
        ),
        Rule.new(
          id: 8,
          lhs: grammar.find_symbol_by_s_value!("$@3"),
          rhs: [],
          token_code: T::UserCode.new(s_value: " code 4 "),
          position_in_original_rule_rhs: 1,
          nullable: true,
          precedence_sym: nil,
          lineno: 66,
        ),
        Rule.new(
          id: 9,
          lhs: grammar.find_symbol_by_s_value!("$@4"),
          rhs: [],
          token_code: T::UserCode.new(s_value: " code 5 "),
          position_in_original_rule_rhs: 5,
          nullable: true,
          precedence_sym: nil,
          lineno: 66,
        ),
        Rule.new(
          id: 10,
          lhs: grammar.find_symbol_by_s_value!("class"),
          rhs: [
            grammar.find_symbol_by_s_value!("keyword_class"),
            grammar.find_symbol_by_s_value!("$@3"),
            grammar.find_symbol_by_s_value!("tSTRING"),
            grammar.find_symbol_by_s_value!("'?'"),
            grammar.find_symbol_by_s_value!("keyword_end"),
            grammar.find_symbol_by_s_value!("$@4"),
          ],
          token_code: nil,
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("'>'"),
          lineno: 66,
        ),
        Rule.new(
          id: 11,
          lhs: grammar.find_symbol_by_s_value!("strings_1"),
          rhs: [
            grammar.find_symbol_by_s_value!("string_1"),
          ],
          token_code: nil,
          nullable: false,
          precedence_sym: nil,
          lineno: 69,
        ),
        Rule.new(
          id: 12,
          lhs: grammar.find_symbol_by_s_value!("strings_2"),
          rhs: [
            grammar.find_symbol_by_s_value!("string_1"),
          ],
          token_code: nil,
          nullable: false,
          precedence_sym: nil,
          lineno: 72,
        ),
        Rule.new(
          id: 13,
          lhs: grammar.find_symbol_by_s_value!("strings_2"),
          rhs: [
            grammar.find_symbol_by_s_value!("string_2"),
          ],
          token_code: nil,
          nullable: false,
          precedence_sym: nil,
          lineno: 73,
        ),
        Rule.new(
          id: 14,
          lhs: grammar.find_symbol_by_s_value!("string_1"),
          rhs: [
            grammar.find_symbol_by_s_value!("string"),
          ],
          token_code: nil,
          nullable: false,
          precedence_sym: nil,
          lineno: 76,
        ),
        Rule.new(
          id: 15,
          lhs: grammar.find_symbol_by_s_value!("string_2"),
          rhs: [
            grammar.find_symbol_by_s_value!("string"),
            grammar.find_symbol_by_s_value!("'+'"),
          ],
          token_code: nil,
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("'+'"),
          lineno: 79,
        ),
        Rule.new(
          id: 16,
          lhs: grammar.find_symbol_by_s_value!("string"),
          rhs: [
            grammar.find_symbol_by_s_value!("tSTRING"),
          ],
          token_code: nil,
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("tSTRING"),
          lineno: 82,
        ),
        Rule.new(
          id: 17,
          lhs: grammar.find_symbol_by_s_value!("unused"),
          rhs: [
            grammar.find_symbol_by_s_value!("tNUMBER"),
          ],
          token_code: nil,
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("tNUMBER"),
          lineno: 85,
        ),
      ])
    end

    it "start" do
      path = "common/start.y"
      y = File.read(fixture_path(path))
      grammar = Lrama::Parser.new(y, path).parse
      grammar.prepare
      grammar.validate!

      expect(grammar.nterms.sort_by(&:number)).to match_symbols([
        Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number:  5, tag: nil, term: false, token_id: 0, nullable: false),
        Sym.new(id: Sym::Id.new(name: "number", kind: :ident),  alias_name: nil, number:  6, tag: nil, term: false, token_id: 1, nullable: false),
        Sym.new(id: Sym::Id.new(name: "sum", kind: :ident),     alias_name: nil, number:  7, tag: nil, term: false, token_id: 2, nullable: false),
      ])

      expect(grammar.rules).to eq([
        Rule.new(
          id: 0,
          lhs: grammar.find_symbol_by_s_value!("$accept"),
          rhs: [
            grammar.find_symbol_by_s_value!("sum"),
            grammar.find_symbol_by_s_value!("YYEOF"),
          ],
          token_code: nil,
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
          lineno: 10,
        ),
        Rule.new(
          id: 1,
          lhs: grammar.find_symbol_by_s_value!("number"),
          rhs: [
            grammar.find_symbol_by_s_value!("NUM"),
          ],
          token_code: nil,
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("NUM"),
          lineno: 14,
        ),
        Rule.new(
          id: 2,
          lhs: grammar.find_symbol_by_s_value!("sum"),
          rhs: [
            grammar.find_symbol_by_s_value!("number"),
            grammar.find_symbol_by_s_value!("'+'"),
            grammar.find_symbol_by_s_value!("number")
          ],
          token_code: nil,
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("'+'"),
          lineno: 17,
        ),
      ])
    end

    it "nullable" do
      path = "common/nullable.y"
      y = File.read(fixture_path(path))
      grammar = Lrama::Parser.new(y, path).parse
      grammar.prepare
      grammar.validate!

      expect(grammar.nterms.sort_by(&:number)).to match_symbols([
        Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident),       alias_name: nil, number:  6, tag: nil, term: false, token_id: 0, nullable: false),
        Sym.new(id: Sym::Id.new(name: "program", kind: :ident),       alias_name: nil, number:  7, tag: nil, term: false, token_id: 1, nullable: true),
        Sym.new(id: Sym::Id.new(name: "stmt", kind: :ident),          alias_name: nil, number:  8, tag: nil, term: false, token_id: 2, nullable: true),
        Sym.new(id: Sym::Id.new(name: "expr", kind: :ident),          alias_name: nil, number:  9, tag: nil, term: false, token_id: 3, nullable: false),
        Sym.new(id: Sym::Id.new(name: "opt_expr", kind: :ident),      alias_name: nil, number: 10, tag: nil, term: false, token_id: 4, nullable: true),
        Sym.new(id: Sym::Id.new(name: "opt_semicolon", kind: :ident), alias_name: nil, number: 11, tag: nil, term: false, token_id: 5, nullable: true),
        Sym.new(id: Sym::Id.new(name: "opt_colon", kind: :ident),     alias_name: nil, number: 12, tag: nil, term: false, token_id: 6, nullable: true),
      ])
      expect(grammar.rules).to eq([
        Rule.new(
          id: 0,
          lhs: grammar.find_symbol_by_s_value!("$accept"),
          rhs: [
            grammar.find_symbol_by_s_value!("program"),
            grammar.find_symbol_by_s_value!("YYEOF"),
          ],
          token_code: nil,
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
          lineno: 15,
        ),
        Rule.new(
          id: 1,
          lhs: grammar.find_symbol_by_s_value!("program"),
          rhs: [
            grammar.find_symbol_by_s_value!("stmt"),
          ],
          token_code: nil,
          nullable: true,
          precedence_sym: nil,
          lineno: 15,
        ),
        Rule.new(
          id: 2,
          lhs: grammar.find_symbol_by_s_value!("stmt"),
          rhs: [
            grammar.find_symbol_by_s_value!("expr"),
            grammar.find_symbol_by_s_value!("opt_semicolon"),
          ],
          token_code: nil,
          nullable: false,
          precedence_sym: nil,
          lineno: 17,
        ),
        Rule.new(
          id: 3,
          lhs: grammar.find_symbol_by_s_value!("stmt"),
          rhs: [
            grammar.find_symbol_by_s_value!("opt_expr"),
            grammar.find_symbol_by_s_value!("opt_colon"),
          ],
          token_code: nil,
          nullable: true,
          precedence_sym: nil,
          lineno: 18,
        ),
        Rule.new(
          id: 4,
          lhs: grammar.find_symbol_by_s_value!("stmt"),
          rhs: [],
          token_code: nil,
          nullable: true,
          precedence_sym: nil,
          lineno: 19,
        ),
        Rule.new(
          id: 5,
          lhs: grammar.find_symbol_by_s_value!("expr"),
          rhs: [
            grammar.find_symbol_by_s_value!("tNUMBER"),
          ],
          token_code: nil,
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("tNUMBER"),
          lineno: 22,
        ),
        Rule.new(
          id: 6,
          lhs: grammar.find_symbol_by_s_value!("opt_expr"),
          rhs: [],
          token_code: nil,
          nullable: true,
          precedence_sym: nil,
          lineno: 24,
        ),
        Rule.new(
          id: 7,
          lhs: grammar.find_symbol_by_s_value!("opt_expr"),
          rhs: [
            grammar.find_symbol_by_s_value!("expr"),
          ],
          token_code: nil,
          nullable: false,
          precedence_sym: nil,
          lineno: 25,
        ),
        Rule.new(
          id: 8,
          lhs: grammar.find_symbol_by_s_value!("opt_semicolon"),
          rhs: [],
          token_code: nil,
          nullable: true,
          precedence_sym: nil,
          lineno: 28,
        ),
        Rule.new(
          id: 9,
          lhs: grammar.find_symbol_by_s_value!("opt_semicolon"),
          rhs: [
            grammar.find_symbol_by_s_value!("';'"),
          ],
          token_code: nil,
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("';'"),
          lineno: 29,
        ),
        Rule.new(
          id: 10,
          lhs: grammar.find_symbol_by_s_value!("opt_colon"),
          rhs: [],
          token_code: nil,
          nullable: true,
          precedence_sym: nil,
          lineno: 32,
        ),
        Rule.new(
          id: 11,
          lhs: grammar.find_symbol_by_s_value!("opt_colon"),
          rhs: [
            grammar.find_symbol_by_s_value!("'.'"),
          ],
          token_code: nil,
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("'.'"),
          lineno: 33,
        ),
      ])
    end

    [
      "%type <i> start\n%type <l> start",
      "%nterm <i> start\n%type <i> start",
      "%type <i> start\n%nterm <l> start",
    ].each do |declarations|
      it "rejects a redeclared nonterminal type: #{declarations.inspect}" do
        y = "%union { int i; long l; }\n#{declarations}\n%%\nstart: %empty;\n"

        expect { Lrama::Parser.new(y, "redeclared_type.y").parse }
          .to raise_error(/redeclared_type.y:3:\d+: %type redeclaration for start.*redeclared_type.y:2:\d+: previous declaration/m)
      end
    end

    ["%type <i> start\n%nterm start", "%nterm start\n%type <i> start"].each do |declarations|
      it "keeps a nonterminal type across an untyped declaration: #{declarations.inspect}" do
        y = "%union { int i; }\n#{declarations}\n%%\nstart: %empty;\n"
        grammar = Lrama::Parser.new(y, "redeclared_type.y").parse
        grammar.prepare

        expect(grammar.find_symbol_by_s_value!("start").tag).to eq(T::Tag.new(s_value: "<i>"))
      end
    end

    [
      "%left PLUS\n%token <i> PLUS \"+\"",
      "%token PLUS \"+\"\n%type <i> PLUS\n%left PLUS",
      "%type <i> PLUS\n%token PLUS \"+\"\n%left PLUS",
      "%token PLUS \"+\"\n%left <i> PLUS",
      "%left <i> PLUS\n%token PLUS \"+\"",
      "%token <i> PLUS \"+\"\n%left PLUS",
    ].each do |declarations|
      it "preserves token metadata across declarations: #{declarations.inspect}" do
        y = <<~GRAMMAR
          %union { int i; }
          #{declarations}
          %type <i> start
          %%
          start: PLUS "+" { $$ = $1 + $2; };
        GRAMMAR
        grammar = Lrama::Parser.new(y, "redeclared_token.y").parse
        grammar.prepare
        grammar.validate!

        token = grammar.find_symbol_by_s_value!("PLUS")
        rule = grammar.rules.last
        expect(token.alias_name).to eq('"+"')
        expect(token.tag).to eq(T::Tag.new(s_value: "<i>"))
        expect(token.precedence).to eq(Precedence.new(type: :left, symbol: nil, precedence: 0, lineno: nil))
        expect(rule.rhs).to eq([token, token])
        expect(rule.translated_code(grammar)).to eq(" (yyval.i) = (yyvsp[-1].i) + (yyvsp[0].i); ")
      end
    end

    [
      "%token <i> PLUS\n%token <i> PLUS",
      "%token <i> PLUS\n%type <l> PLUS",
      "%type <l> PLUS\n%token <i> PLUS",
      "%token <i> PLUS\n%token <l> PLUS",
      "%token <i> PLUS\n%left <i> PLUS",
      "%left <i> PLUS\n%token <l> PLUS",
      "%token <i> PLUS 300\n%token <i> PLUS 300",
    ].each do |declarations|
      it "rejects a redeclared token type: #{declarations.inspect}" do
        y = "%union { int i; long l; }\n#{declarations}\n%%\nstart: PLUS;\n"

        expect { Lrama::Parser.new(y, "redeclared_token.y").parse }
          .to raise_error(/redeclared_token.y:3:\d+: %type redeclaration for PLUS.*previous declaration/m)
      end
    end

    ["%token <i> PLUS 300 \"+\"", "%left <i> PLUS\n%token PLUS 300 \"+\""].each do |declaration|
      it "preserves metadata when repeating a numbered token: #{declaration.inspect}" do
        y = <<~GRAMMAR
          %union { int i; }
          #{declaration}
          %token PLUS 300
          %type <i> start
          %%
          start: "+" { $$ = $1; };
        GRAMMAR
        grammar = Lrama::Parser.new(y, "redeclared_token.y").parse
        grammar.prepare
        grammar.validate!

        token = grammar.find_symbol_by_s_value!("PLUS")
        expect(token.token_id).to eq(300)
        expect(token.alias_name).to eq('"+"')
        expect(token.tag).to eq(T::Tag.new(s_value: "<i>"))
        expect(grammar.rules.last.translated_code(grammar)).to eq(" (yyval.i) = (yyvsp[0].i); ")
      end
    end

    it "rejects changing the code of a declared token" do
      y = "%token PLUS 300\n%token PLUS 301\n%%\nstart: PLUS;\n"

      expect { Lrama::Parser.new(y, "redeclared_token.y").parse }
        .to raise_error(/redeclared_token.y:2:7: redefining code of token PLUS/)
    end

    ["A B", "B"].each do |rhs|
      it "rejects a duplicate token code when the rule uses #{rhs.inspect}" do
        y = "%token A 300\n%token B 300\n%%\nstart: #{rhs};\n"

        expect { Lrama::Parser.new(y, "duplicate_token.y").parse }
          .to raise_error(/duplicate_token.y:2:7: code 300 reassigned to token B/)
      end
    end

    ["%token B", "%left B"].each do |declaration|
      it "rejects assigning an occupied code to an existing token: #{declaration}" do
        y = "%token A 300\n#{declaration}\n%token B 300\n%%\nstart: A B;\n"

        expect { Lrama::Parser.new(y, "duplicate_token.y").parse }
          .to raise_error(/duplicate_token.y:3:7: code 300 reassigned to token B/)
      end
    end

    it "rejects duplicate token codes with distinct string aliases" do
      y = "%token A 300 \"a\"\n%token B 300 \"b\"\n%%\nstart: B;\n"

      expect { Lrama::Parser.new(y, "duplicate_token.y").parse }
        .to raise_error(/duplicate_token.y:2:7: code 300 reassigned to token B/)
    end

    ["", ' "end"'].each do |alias_name|
      it "preserves the EOF symbol when naming token zero#{alias_name}" do
        grammar = Lrama::Parser.new("%token END 0#{alias_name}\n%%\nstart: %empty;\n", "eof.y").parse
        grammar.prepare
        grammar.validate!

        expect(grammar.eof_symbol.name).to eq("END")
        expect(grammar.eof_symbol.token_id).to eq(0)
        expect(grammar.terms.select { |token| token.token_id == 0 }).to eq([grammar.eof_symbol])
      end
    end

    ["", "%token B\n"].each do |declaration|
      it "attaches an additional literal to a later named token: #{declaration.inspect}" do
        y = "%token A \"a\"\n%token A \"b\"\n#{declaration}%token B \"b\"\n%%\nstart: B \"b\";\n"
        grammar = Lrama::Parser.new(y, "redeclared_alias.y").parse
        grammar.prepare
        grammar.validate!

        token = grammar.find_symbol_by_s_value!("B")
        expect(token.alias_name).to eq('"b"')
        expect(grammar.rules.last.rhs).to eq([token, token])
        expect(grammar.terms.map(&:name)).to contain_exactly("YYEOF", "YYerror", "YYUNDEF", "A", "B")
      end
    end

    it "uses the EOF symbol when an additional literal names token zero" do
      y = "%token A \"a\"\n%token A \"b\"\n%token END 0 \"b\"\n%%\nstart: A;\n"
      grammar = Lrama::Parser.new(y, "redeclared_alias.y").parse
      grammar.prepare
      grammar.validate!

      expect(grammar.eof_symbol.name).to eq("END")
      expect(grammar.eof_symbol.alias_name).to eq('"b"')
      expect(grammar.terms.select { |token| token.token_id == 0 }).to eq([grammar.eof_symbol])
      expect(grammar.terms.map(&:name)).to contain_exactly("END", "YYerror", "YYUNDEF", "A")
    end

    it "resolves string aliases in precedence declarations to their named tokens" do
      grammar = Lrama::Pipeline.new.build_grammar(<<~GRAMMAR, "aliases.y")
        %token OR "//" AND "&&" EQ "==" NE "!="
        %right "//"
        %left <i> "&&"
        %nonassoc "==" <i> "!="
        %%
        e: e "//" e | e AND e | e EQ e | e NE e | 'n';
      GRAMMAR

      tokens = %w[OR AND EQ NE].map { |name| grammar.find_symbol_by_s_value!(name) }
      expect(tokens.map { |token| token.precedence.type }).to eq([:right, :left, :nonassoc, :nonassoc])
      expect(tokens.map { |token| token.tag&.s_value }).to eq([nil, "<i>", nil, "<i>"])
      expect(grammar.rules[1].precedence_sym).to equal(tokens.first)
    end

    it "precedence" do
      path = "common/precedence.y"
      y = File.read(fixture_path(path))
      grammar = Lrama::Parser.new(y, path).parse
      grammar.prepare
      grammar.validate!

      expect(grammar.nterms.sort_by(&:number)).to match_symbols([
        Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 16, tag: nil, term: false, token_id: 0, nullable: false),
        Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 17, tag: nil, term: false, token_id: 1, nullable: false),
        Sym.new(id: Sym::Id.new(name: "expr", kind: :ident),    alias_name: nil, number: 18, tag: T::Tag.new(s_value: "<i>"), term: false, token_id: 2, nullable: false),
        Sym.new(id: Sym::Id.new(name: "term", kind: :ident),    alias_name: nil, number: 19, tag: T::Tag.new(s_value: "<i>"), term: false, token_id: 3, nullable: false),
        Sym.new(id: Sym::Id.new(name: "factor", kind: :ident),  alias_name: nil, number: 20, tag: T::Tag.new(s_value: "<i>"), term: false, token_id: 4, nullable: false),
      ])

      expect(grammar.find_symbol_by_s_value!("PLUS").tag).to eq(T::Tag.new(s_value: "<i>"))
      expect(grammar.find_symbol_by_s_value!("MINUS").tag).to eq(T::Tag.new(s_value: "<i>"))
      expect(grammar.find_symbol_by_s_value!("ADD_OP").tag).to eq(T::Tag.new(s_value: "<p>"))
      expect(grammar.find_symbol_by_s_value!("MULT").tag).to eq(T::Tag.new(s_value: "<i>"))
      expect(grammar.find_symbol_by_s_value!("DIV").tag).to eq(T::Tag.new(s_value: "<i>"))
      expect(grammar.find_symbol_by_s_value!("MOD").tag).to eq(T::Tag.new(s_value: "<i>"))
      expect(grammar.find_symbol_by_s_value!("MULT_OP").tag).to eq(T::Tag.new(s_value: "<p>"))
      expect(grammar.find_symbol_by_s_value!("DIV_OP").tag).to eq(nil)
      expect(grammar.find_symbol_by_s_value!("P_MULT_OP").tag).to eq(nil)
      expect(grammar.find_symbol_by_s_value!("P_DIV_OP").tag).to eq(T::Tag.new(s_value: "<p>"))

      expect(grammar.rules).to eq([
        Rule.new(
          id: 0,
          lhs: grammar.find_symbol_by_s_value!("$accept"),
          rhs: [
            grammar.find_symbol_by_s_value!("program"),
            grammar.find_symbol_by_s_value!("YYEOF"),
          ],
          token_code: nil,
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
          lineno: 26,
        ),
        Rule.new(
          id: 1,
          lhs: grammar.find_symbol_by_s_value!("program"),
          rhs: [
            grammar.find_symbol_by_s_value!("expr"),
          ],
          token_code: T::UserCode.new(s_value: " printf(\"Result: %d\\n\", $1); "),
          nullable: false,
          precedence_sym: nil,
          lineno: 26,
        ),
        Rule.new(
          id: 2,
          lhs: grammar.find_symbol_by_s_value!("expr"),
          rhs: [
            grammar.find_symbol_by_s_value!("expr"),
            grammar.find_symbol_by_s_value!("PLUS"),
            grammar.find_symbol_by_s_value!("term"),
          ],
          token_code: T::UserCode.new(s_value: " $$ = $1 + $3; "),
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("PLUS"),
          lineno: 30,
        ),
        Rule.new(
          id: 3,
          lhs: grammar.find_symbol_by_s_value!("expr"),
          rhs: [
            grammar.find_symbol_by_s_value!("expr"),
            grammar.find_symbol_by_s_value!("MINUS"),
            grammar.find_symbol_by_s_value!("term"),
          ],
          token_code: T::UserCode.new(s_value: " $$ = $1 - $3; "),
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("MINUS"),
          lineno: 31,
        ),
        Rule.new(
          id: 4,
          lhs: grammar.find_symbol_by_s_value!("expr"),
          rhs: [
            grammar.find_symbol_by_s_value!("expr"),
            grammar.find_symbol_by_s_value!("ADD_OP"),
            grammar.find_symbol_by_s_value!("term"),
          ],
          token_code: T::UserCode.new(s_value: " $$ = $1 + $3; "),
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("ADD_OP"),
          lineno: 32,
        ),
        Rule.new(
          id: 5,
          lhs: grammar.find_symbol_by_s_value!("expr"),
          rhs: [
            grammar.find_symbol_by_s_value!("term"),
          ],
          token_code: T::UserCode.new(s_value: " $$ = $1; "),
          nullable: false,
          precedence_sym: nil,
          lineno: 33,
        ),
        Rule.new(
          id: 6,
          lhs: grammar.find_symbol_by_s_value!("term"),
          rhs: [
            grammar.find_symbol_by_s_value!("term"),
            grammar.find_symbol_by_s_value!("MULT"),
            grammar.find_symbol_by_s_value!("factor"),
          ],
          token_code: T::UserCode.new(s_value: " $$ = $1 * $3; "),
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("MULT"),
          lineno: 37,
        ),
        Rule.new(
          id: 7,
          lhs: grammar.find_symbol_by_s_value!("term"),
          rhs: [
            grammar.find_symbol_by_s_value!("term"),
            grammar.find_symbol_by_s_value!("DIV"),
            grammar.find_symbol_by_s_value!("factor"),
          ],
          token_code: T::UserCode.new(s_value: " $$ = $1 / $3; "),
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("DIV"),
          lineno: 38,
        ),
        Rule.new(
          id: 8,
          lhs: grammar.find_symbol_by_s_value!("term"),
          rhs: [
            grammar.find_symbol_by_s_value!("term"),
            grammar.find_symbol_by_s_value!("MOD"),
            grammar.find_symbol_by_s_value!("factor"),
          ],
          token_code: T::UserCode.new(s_value: " $$ = $1 % $3; "),
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("MOD"),
          lineno: 39,
        ),
        Rule.new(
          id: 9,
          lhs: grammar.find_symbol_by_s_value!("term"),
          rhs: [
            grammar.find_symbol_by_s_value!("term"),
            grammar.find_symbol_by_s_value!("MULT_OP"),
            grammar.find_symbol_by_s_value!("factor"),
          ],
          token_code: T::UserCode.new(s_value: " $$ = $1 * $3; "),
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("MULT_OP"),
          lineno: 40,
        ),
        Rule.new(
          id: 10,
          lhs: grammar.find_symbol_by_s_value!("term"),
          rhs: [
            grammar.find_symbol_by_s_value!("factor"),
          ],
          token_code: T::UserCode.new(s_value: " $$ = $1; "),
          nullable: false,
          precedence_sym: nil,
          lineno: 41,
        ),
        Rule.new(
          id: 11,
          lhs: grammar.find_symbol_by_s_value!("factor"),
          rhs: [
            grammar.find_symbol_by_s_value!("NUMBER"),
          ],
          token_code: T::UserCode.new(s_value: " $$ = $1; "),
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("NUMBER"),
          lineno: 45,
        ),
        Rule.new(
          id: 12,
          lhs: grammar.find_symbol_by_s_value!("factor"),
          rhs: [
            grammar.find_symbol_by_s_value!("LPAREN"),
            grammar.find_symbol_by_s_value!("expr"),
            grammar.find_symbol_by_s_value!("RPAREN"),
          ],
          token_code: T::UserCode.new(s_value: " $$ = $2; "),
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("RPAREN"),
          lineno: 46,
        ),
      ])
    end

    context 'when parameterized rules' do
      let(:grammar) do
        grammar = Lrama::Parser.new(y, path).parse
        stdlib_grammar = Lrama::Parser.new(File.read("lib/lrama/grammar/stdlib.y"), "lib/lrama/grammar/stdlib.y").parse
        grammar.prepend_parameterized_rules(stdlib_grammar.parameterized_rules)
        grammar.prepare
        grammar.validate!
        grammar
      end
      let(:y) { File.read(fixture_path(path)) }

      context "when parameterized rule names collide" do
        let(:path) { "parameterized_args.y" }
        let(:y) do
          <<~GRAMMAR
            %token a_b c a b_c pair_a_b_c_2
            %rule pair(X, Y): X Y;
            %%
            program: pair(a_b, c) pair(a, b_c) pair(a, b_c)
                   | list(option(pair(a, c))) list(option(pair(b_c, a_b)))
                   | pair_a_b_c;
            pair_a_b_c: a;
          GRAMMAR
        end

        let(:program_rules) { grammar.find_rules_by_symbol!(grammar.find_symbol_by_s_value!("program")) }

        it "keeps argument boundaries and reuses identical calls" do
          first, second, repeated = program_rules.first.rhs
          expect(grammar.find_rules_by_symbol!(first).first.rhs.map(&:name)).to eq(%w[a_b c])
          expect(grammar.find_rules_by_symbol!(second).first.rhs.map(&:name)).to eq(%w[a b_c])
          expect(repeated).to equal(second)
        end

        it "reserves terminal and nonterminal names before generating names" do
          explicit = program_rules.last.rhs.first
          expect(grammar.find_rules_by_symbol!(explicit).map { |rule| rule.rhs.map(&:name) }).to eq([["a"]])
        end

        it "keeps deeply nested arguments distinct in recursive calls" do
          lists = program_rules[1].rhs
          expect(lists.uniq.size).to eq(2)
          lists.each do |list|
            expect(grammar.find_rules_by_symbol!(list).last.rhs.first).to equal(list)
          end
        end
      end

      context "when parameterized arguments have suffixes" do
        let(:path) { "parameterized_args.y" }

        { "?" => "option", "+" => "nonempty_list", "*" => "list" }.each do |suffix, name|
          context "with #{suffix}" do
            let(:y) do
              <<~GRAMMAR
                %token A B
                %rule triple(X, Y, Z): X Y Z;
                %rule wrapped(X): triple(X#{suffix}, B#{suffix}, 'c'#{suffix});
                %%
                program: triple(A#{suffix}, B#{suffix}, 'c'#{suffix}) wrapped(A);
              GRAMMAR
            end

            it "expands suffixes in every argument position and in rule definitions" do
              triple = "triple_#{name}_A_#{name}_B_#{name}_'c'"
              expect(grammar.rules.map { |rule| [rule.lhs.id.name, rule.rhs.map { |sym| sym.id.name }] }).to include(
                [triple, ["#{name}_A", "#{name}_B", "#{name}_'c'"]],
                ["wrapped_A", [triple]],
                ["program", [triple, "wrapped_A"]]
              )
            end

            it "preserves each suffixed argument's source range" do
              args = grammar.nodes.last.rhs.first.args
              expect(args.map { |arg| [arg.location.first_line, arg.location.first_column, arg.location.last_line, arg.location.last_column] }).to eq([
                [5, 16, 5, 18],
                [5, 20, 5, 22],
                [5, 24, 5, 28],
              ])
            end
          end
        end

        context "with a nested optional argument" do
          let(:y) { "%token A\n%%\nprogram: list(A?);\n" }

          it "expands list(A?) as list(option(A))" do
            expect(grammar.rules.map { |rule| [rule.lhs.id.name, rule.rhs.map { |sym| sym.id.name }] }).to eq([
              ["$accept", ["program", "YYEOF"]],
              ["list_option_A", []],
              ["option_A", []],
              ["option_A", ["A"]],
              ["list_option_A", ["list_option_A", "option_A"]],
              ["program", ["list_option_A"]],
            ])
          end
        end
      end

      context "when parameterized arguments contain nested calls" do
        let(:path) { "parameterized_args.y" }
        let(:y) do
          <<~GRAMMAR
            %token A B
            %rule triple(X, Y, Z): X Y Z;
            %%
            program: triple(
              option(A),
              list(
                B
              ),
              option('c')
            );
          GRAMMAR
        end

        it "preserves each nested call's source range" do
          args = grammar.nodes.last.rhs.first.args
          expect(args.map { |arg| [arg.location.first_line, arg.location.first_column, arg.location.last_line, arg.location.last_column] }).to eq([
            [5, 2, 5, 11],
            [6, 2, 8, 3],
            [9, 2, 9, 13],
          ])
        end
      end

      context "when stdlib" do
        context "when option" do
          let(:path) { "parameterized/stdlib/option.y" }

          it "expands parameterized rules" do
            expect(grammar.nterms.sort_by(&:number)).to match_symbols([
              Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 5, tag: nil, term: false, token_id: 0, nullable: false),
              Sym.new(id: Sym::Id.new(name: "option_number", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 1, nullable: true),
              Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 7, tag: nil, term: false, token_id: 2, nullable: true),
              Sym.new(id: Sym::Id.new(name: "option_number_alias", kind: :ident), alias_name: nil, number: 8, tag: nil, term: false, token_id: 3, nullable: true),
              Sym.new(id: Sym::Id.new(name: "alias", kind: :ident), alias_name: nil, number: 9, tag: nil, term: false, token_id: 4, nullable: true),
            ])

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("program"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 20,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("option_number"),
                rhs: [],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 20,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("option_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 20,
              ),
              Rule.new(
                id: 3,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("option_number"),
                ],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 20,
              ),
              Rule.new(
                id: 4,
                lhs: grammar.find_symbol_by_s_value!("option_number_alias"),
                rhs: [],
                nullable: true,
                precedence_sym: nil,
                lineno: 23,
              ),
              Rule.new(
                id: 5,
                lhs: grammar.find_symbol_by_s_value!("option_number_alias"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number_alias"),
                ],
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number_alias"),
                lineno: 23,
              ),
              Rule.new(
                id: 6,
                lhs: grammar.find_symbol_by_s_value!("alias"),
                rhs: [
                  grammar.find_symbol_by_s_value!("option_number_alias"),
                ],
                nullable: true,
                precedence_sym: nil,
                lineno: 23,
              ),
            ])
          end
        end

        context "when option with whitespece before parentheses" do
          let(:path) { "parameterized/stdlib/option.y" }
          let(:y) do
            y = File.read(fixture_path(path))
            y.sub('option(', 'option  (')
          end

          it "expands parameterized rules" do
            expect(grammar.nterms.sort_by(&:number)).to match_symbols([
              Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 5, tag: nil, term: false, token_id: 0, nullable: false),
              Sym.new(id: Sym::Id.new(name: "option_number", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 1, nullable: true),
              Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 7, tag: nil, term: false, token_id: 2, nullable: true),
              Sym.new(id: Sym::Id.new(name: "option_number_alias", kind: :ident), alias_name: nil, number: 8, tag: nil, term: false, token_id: 3, nullable: true),
              Sym.new(id: Sym::Id.new(name: "alias", kind: :ident), alias_name: nil, number: 9, tag: nil, term: false, token_id: 4, nullable: true),
            ])

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("program"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 20,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("option_number"),
                rhs: [],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 20,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("option_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 20,
              ),
              Rule.new(
                id: 3,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("option_number"),
                ],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 20,
              ),
              Rule.new(
                id: 4,
                lhs: grammar.find_symbol_by_s_value!("option_number_alias"),
                rhs: [],
                nullable: true,
                precedence_sym: nil,
                lineno: 23,
              ),
              Rule.new(
                id: 5,
                lhs: grammar.find_symbol_by_s_value!("option_number_alias"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number_alias"),
                ],
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number_alias"),
                lineno: 23,
              ),
              Rule.new(
                id: 6,
                lhs: grammar.find_symbol_by_s_value!("alias"),
                rhs: [
                  grammar.find_symbol_by_s_value!("option_number_alias"),
                ],
                nullable: true,
                precedence_sym: nil,
                lineno: 23,
              ),
            ])
          end
        end

        context "when option between rhs" do
          let(:path) { "parameterized/stdlib/option_between_rhs.y" }

          it "expands parameterized rules" do
            expect(grammar.nterms.sort_by(&:number)).to match_symbols([
              Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 0, nullable: false),
              Sym.new(id: Sym::Id.new(name: "option_bar", kind: :ident), alias_name: nil, number: 7, tag: nil, term: false, token_id: 1, nullable: true),
              Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 8, tag: nil, term: false, token_id: 2, nullable: false),
            ])

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("program"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 21,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("option_bar"),
                rhs: [],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 21,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("option_bar"),
                rhs: [
                  grammar.find_symbol_by_s_value!("bar")
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("bar"),
                lineno: 21,
              ),
              Rule.new(
                id: 3,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("foo"),
                  grammar.find_symbol_by_s_value!("option_bar"),
                  grammar.find_symbol_by_s_value!("baz"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("baz"),
                lineno: 21,
              ),
            ])
          end
        end

        context "when option with tag" do
          let(:path) { "parameterized/stdlib/option_with_tag.y" }

          it "expands parameterized rules" do
            expect(grammar.nterms.sort_by(&:number)).to match_symbols([
              Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 5, tag: nil, term: false, token_id: 0, nullable: false),
              Sym.new(id: Sym::Id.new(name: "option_number", kind: :ident), alias_name: nil, number: 6, tag: T::Tag.new(s_value: "<i>"), term: false, token_id: 1, nullable: true),
              Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 7, tag: nil, term: false, token_id: 2, nullable: true),
              Sym.new(id: Sym::Id.new(name: "option_number_alias", kind: :ident), alias_name: nil, number: 8, tag: T::Tag.new(s_value: "<i>"), term: false, token_id: 3, nullable: true),
              Sym.new(id: Sym::Id.new(name: "alias", kind: :ident), alias_name: nil, number: 9, tag: nil, term: false, token_id: 4, nullable: true),
            ])

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("program"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 20,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("option_number"),
                rhs: [],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 20,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("option_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number"),
                ],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 20,
              ),
              Rule.new(
                id: 3,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("option_number"),
                ],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 20,
              ),
              Rule.new(
                id: 4,
                lhs: grammar.find_symbol_by_s_value!("option_number_alias"),
                rhs: [],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                nullable: true,
                precedence_sym: nil,
                lineno: 23,
              ),
              Rule.new(
                id: 5,
                lhs: grammar.find_symbol_by_s_value!("option_number_alias"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number_alias"),
                ],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number_alias"),
                lineno: 23,
              ),
              Rule.new(
                id: 6,
                lhs: grammar.find_symbol_by_s_value!("alias"),
                rhs: [
                  grammar.find_symbol_by_s_value!("option_number_alias"),
                ],
                nullable: true,
                precedence_sym: nil,
                lineno: 23,
              ),
            ])
          end
        end

        context "when ioption" do
          let(:path) { "parameterized/stdlib/ioption.y" }

          it "expands parameterized rules" do
            expect(grammar.nterms.sort_by(&:number)).to match_symbols([
              Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 4, tag: nil, term: false, token_id: 0, nullable: false),
              Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 5, tag: nil, term: false, token_id: 1, nullable: true),
            ])

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("program"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 19,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 19,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 19,
              ),
            ])
          end
        end

        context "when preceded" do
          let(:path) { "parameterized/stdlib/preceded.y" }

          it "expands parameterized rules" do
            expect(grammar.nterms.sort_by(&:number)).to match_symbols([
              Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 5, tag: nil, term: false, token_id: 0, nullable: false),
              Sym.new(id: Sym::Id.new(name: "preceded_'('_number", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 1, nullable: false),
              Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 7, tag: nil, term: false, token_id: 2, nullable: false),
            ])

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("program"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 19,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("preceded_'('_number"),
                rhs: [
                  grammar.find_symbol_by_number!(4),
                  grammar.find_symbol_by_s_value!("number"),
                ],
                token_code: T::UserCode.new(s_value: " $$ = $2; "),
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 19,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("preceded_'('_number"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: nil,
                lineno: 19,
              )
            ])
          end
        end

        context "when terminated" do
          let(:path) { "parameterized/stdlib/terminated.y" }

          it "expands parameterized rules" do
            expect(grammar.nterms.sort_by(&:number)).to match_symbols([
              Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 5, tag: nil, term: false, token_id: 0, nullable: false),
              Sym.new(id: Sym::Id.new(name: "terminated_number_')'", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 1, nullable: false),
              Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 7, tag: nil, term: false, token_id: 2, nullable: false),
            ])

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("program"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 19,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("terminated_number_')'"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number"),
                  grammar.find_symbol_by_number!(4),
                ],
                token_code: T::UserCode.new(s_value: " $$ = $1; "),
                nullable: false,
                precedence_sym: grammar.find_symbol_by_number!(4),
                lineno: 19,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("terminated_number_')'"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: nil,
                lineno: 19,
              )
            ])
          end
        end

        context "when delimited" do
          let(:path) { "parameterized/stdlib/delimited.y" }

          it "expands parameterized rules" do
            expect(grammar.nterms.sort_by(&:number)).to match_symbols([
              Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 0, nullable: false),
              Sym.new(id: Sym::Id.new(name: "delimited_'('_number_')'", kind: :ident), alias_name: nil, number: 7, tag: nil, term: false, token_id: 1, nullable: false),
              Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 8, tag: nil, term: false, token_id: 2, nullable: false),
            ])

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("program"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 19,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("delimited_'('_number_')'"),
                rhs: [
                  grammar.find_symbol_by_number!(4),
                  grammar.find_symbol_by_s_value!("number"),
                  grammar.find_symbol_by_number!(5),
                ],
                token_code: T::UserCode.new(s_value: " $$ = $2; "),
                nullable: false,
                precedence_sym: grammar.find_symbol_by_number!(5),
                lineno: 19,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("delimited_'('_number_')'"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: nil,
                lineno: 19,
              )
            ])
          end
        end

        context "when nonempty list" do
          let(:path) { "parameterized/stdlib/nonempty_list.y" }

          it "expands parameterized rules" do
            expect(grammar.nterms.sort_by(&:number)).to match_symbols([
              Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 5, tag: nil, term: false, token_id: 0, nullable: false),
              Sym.new(id: Sym::Id.new(name: "nonempty_list_number", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 1, nullable: false),
              Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 7, tag: nil, term: false, token_id: 2, nullable: false),
              Sym.new(id: Sym::Id.new(name: "nonempty_list_number_alias", kind: :ident), alias_name: nil, number: 8, tag: nil, term: false, token_id: 3, nullable: false),
              Sym.new(id: Sym::Id.new(name: "alias", kind: :ident), alias_name: nil, number: 9, tag: nil, term: false, token_id: 4, nullable: false),
            ])

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("program"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 20,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("nonempty_list_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 20,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("nonempty_list_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("nonempty_list_number"),
                  grammar.find_symbol_by_s_value!("number"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 20,
              ),
              Rule.new(
                id: 3,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("nonempty_list_number"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: nil,
                lineno: 20,
              ),
              Rule.new(
                id: 4,
                lhs: grammar.find_symbol_by_s_value!("nonempty_list_number_alias"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number_alias"),
                ],
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number_alias"),
                lineno: 23,
              ),
              Rule.new(
                id: 5,
                lhs: grammar.find_symbol_by_s_value!("nonempty_list_number_alias"),
                rhs: [
                  grammar.find_symbol_by_s_value!("nonempty_list_number_alias"),
                  grammar.find_symbol_by_s_value!("number_alias"),
                ],
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number_alias"),
                lineno: 23,
              ),
              Rule.new(
                id: 6,
                lhs: grammar.find_symbol_by_s_value!("alias"),
                rhs: [
                  grammar.find_symbol_by_s_value!("nonempty_list_number_alias"),
                ],
                nullable: false,
                precedence_sym: nil,
                lineno: 23,
              ),
            ])
          end
        end

        context "when list" do
          let(:path) { "parameterized/stdlib/list.y" }

          it "expands parameterized rules" do
            expect(grammar.nterms.sort_by(&:number)).to match_symbols([
              Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 5, tag: nil, term: false, token_id: 0, nullable: false),
              Sym.new(id: Sym::Id.new(name: "list_number", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 1, nullable: true),
              Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 7, tag: nil, term: false, token_id: 2, nullable: true),
              Sym.new(id: Sym::Id.new(name: "list_number_alias", kind: :ident), alias_name: nil, number: 8, tag: nil, term: false, token_id: 3, nullable: true),
              Sym.new(id: Sym::Id.new(name: "alias", kind: :ident), alias_name: nil, number: 9, tag: nil, term: false, token_id: 4, nullable: true),
            ])

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("program"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 20,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("list_number"),
                rhs: [],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 20,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("list_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("list_number"),
                  grammar.find_symbol_by_s_value!("number"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 20,
              ),
              Rule.new(
                id: 3,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("list_number"),
                ],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 20,
              ),
              Rule.new(
                id: 4,
                lhs: grammar.find_symbol_by_s_value!("list_number_alias"),
                rhs: [],
                nullable: true,
                precedence_sym: nil,
                lineno: 23,
              ),
              Rule.new(
                id: 5,
                lhs: grammar.find_symbol_by_s_value!("list_number_alias"),
                rhs: [
                  grammar.find_symbol_by_s_value!("list_number_alias"),
                  grammar.find_symbol_by_s_value!("number_alias"),
                ],
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number_alias"),
                lineno: 23,
              ),
              Rule.new(
                id: 6,
                lhs: grammar.find_symbol_by_s_value!("alias"),
                rhs: [
                  grammar.find_symbol_by_s_value!("list_number_alias"),
                ],
                nullable: true,
                precedence_sym: nil,
                lineno: 23,
              ),
            ])
          end
        end

        context "when separated_nonempty_list" do
          let(:path) { "parameterized/stdlib/separated_nonempty_list.y" }

          it "expands parameterized rules" do
            expect(grammar.nterms.sort_by(&:number)).to match_symbols([
              Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 5, tag: nil, term: false, token_id: 0, nullable: false),
              Sym.new(id: Sym::Id.new(name: "separated_nonempty_list_','_number", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 1, nullable: false),
              Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 7, tag: nil, term: false, token_id: 2, nullable: false),
            ])

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("program"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 19,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("separated_nonempty_list_','_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 19,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("separated_nonempty_list_','_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("separated_nonempty_list_','_number"),
                  grammar.find_symbol_by_number!(4),
                  grammar.find_symbol_by_s_value!("number"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 19,
              ),
              Rule.new(
                id: 3,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("separated_nonempty_list_','_number"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: nil,
                lineno: 19,
              ),
            ])
          end
        end

        context "when separated_list" do
          let(:path) { "parameterized/stdlib/separated_list.y" }

          it "expands parameterized rules" do
            expect(grammar.nterms.sort_by(&:number)).to match_symbols([
              Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 5, tag: nil, term: false, token_id: 0, nullable: false),
              Sym.new(id: Sym::Id.new(name: "option_separated_nonempty_list_','_number", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 1, nullable: true),
              Sym.new(id: Sym::Id.new(name: "separated_nonempty_list_','_number", kind: :ident), alias_name: nil, number: 7, tag: nil, term: false, token_id: 2, nullable: false),
              Sym.new(id: Sym::Id.new(name: "separated_list_','_number", kind: :ident), alias_name: nil, number: 8, tag: nil, term: false, token_id: 3, nullable: true),
              Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 9, tag: nil, term: false, token_id: 4, nullable: true),
            ])

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("program"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 19,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("option_separated_nonempty_list_','_number"),
                rhs: [],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 19,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("separated_nonempty_list_','_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 19,
              ),
              Rule.new(
                id: 3,
                lhs: grammar.find_symbol_by_s_value!("separated_nonempty_list_','_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("separated_nonempty_list_','_number"),
                  grammar.find_symbol_by_number!(4),
                  grammar.find_symbol_by_s_value!("number"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 19,
              ),
              Rule.new(
                id: 4,
                lhs: grammar.find_symbol_by_s_value!("option_separated_nonempty_list_','_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("separated_nonempty_list_','_number"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: nil,
                lineno: 19,
              ),
              Rule.new(
                id: 5,
                lhs: grammar.find_symbol_by_s_value!("separated_list_','_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("option_separated_nonempty_list_','_number"),
                ],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 19,
              ),
              Rule.new(
                id: 6,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("separated_list_','_number"),
                ],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 19,
              ),
            ])
          end
        end
      end

      context "when user defined rules" do
        context "when basic" do
          let(:path) { "parameterized/user_defined/basic.y" }

          it "expands parameterized rules" do
            expect(grammar.nterms.sort_by(&:number)).to match_symbols([
              Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 4, tag: nil, term: false, token_id: 0, nullable: false),
              Sym.new(id: Sym::Id.new(name: "defined_option_number", kind: :ident), alias_name: nil, number: 5, tag: T::Tag.new(s_value: "<i>"), term: false, token_id: 1, nullable: true),
              Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 2, nullable: true),
              Sym.new(id: Sym::Id.new(name: "defined_list_number", kind: :ident), alias_name: nil, number: 7, tag: T::Tag.new(s_value: "<i>"), term: false, token_id: 3, nullable: true),
            ])

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("program"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 23,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("defined_option_number"),
                rhs: [],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 23,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("defined_option_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number"),
                ],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 23,
              ),
              Rule.new(
                id: 3,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("defined_option_number"),
                ],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 23,
              ),
              Rule.new(
                id: 4,
                lhs: grammar.find_symbol_by_s_value!("defined_list_number"),
                rhs: [],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 24,
              ),
              Rule.new(
                id: 5,
                lhs: grammar.find_symbol_by_s_value!("defined_list_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("defined_list_number"),
                  grammar.find_symbol_by_s_value!("number"),
                ],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 24,
              ),
              Rule.new(
                id: 6,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("defined_list_number"),
                ],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 24,
              ),
            ])
          end
        end

        context "with tag" do
          let(:path) { "parameterized/user_defined/with_tag.y" }

          it "expands parameterized rules" do
            expect(grammar.nterms.sort_by(&:number)).to match_symbols([
              Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 5, tag: nil, term: false, token_id: 0, nullable: false),
              Sym.new(id: Sym::Id.new(name: "with_tag_number", kind: :ident), alias_name: nil, number: 6, tag: T::Tag.new(s_value: "<i>"), term: false, token_id: 1, nullable: false),
              Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 7, tag: nil, term: false, token_id: 2, nullable: false),
              Sym.new(id: Sym::Id.new(name: "with_tag_string", kind: :ident), alias_name: nil, number: 8, tag: T::Tag.new(s_value: "<s>"), term: false, token_id: 3, nullable: false),
            ])

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("program"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 24,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("with_tag_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number"),
                ],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: T::UserCode.new(s_value: " $$ = $1; "),
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 24,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("with_tag_number"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: nil,
                lineno: 24,
              ),
              Rule.new(
                id: 3,
                lhs: grammar.find_symbol_by_s_value!("with_tag_string"),
                rhs: [
                  grammar.find_symbol_by_s_value!("string"),
                ],
                lhs_tag: T::Tag.new(s_value: "<s>"),
                token_code: T::UserCode.new(s_value: " $$ = $1; "),
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("string"),
                lineno: 25,
              ),
              Rule.new(
                id: 4,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("with_tag_string"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: nil,
                lineno: 25,
              ),
            ])
          end
        end

        context "when multi arguments" do
          let(:path) { "parameterized/user_defined/multi_arguments.y" }

          it "expands parameterized rules" do
            expect(grammar.nterms.sort_by(&:number)).to match_symbols([
              Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 5, tag: nil, term: false, token_id: 0, nullable: false),
              Sym.new(id: Sym::Id.new(name: "pair_number_string", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 1, nullable: false),
              Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 7, tag: nil, term: false, token_id: 2, nullable: false),
              Sym.new(id: Sym::Id.new(name: "pair_number_number", kind: :ident), alias_name: nil, number: 8, tag: nil, term: false, token_id: 3, nullable: false),
            ])

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("program"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 25,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("pair_number_string"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number"),
                ],
                lhs_tag: nil,
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 25,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("pair_number_string"),
                rhs: [
                  grammar.find_symbol_by_s_value!("string"),
                ],
                lhs_tag: nil,
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("string"),
                lineno: 25,
              ),
              Rule.new(
                id: 3,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("pair_number_string"),
                ],
                lhs_tag: nil,
                token_code: nil,
                nullable: false,
                precedence_sym: nil,
                lineno: 25,
              ),
              Rule.new(
                id: 4,
                lhs: grammar.find_symbol_by_s_value!("pair_number_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number"),
                ],
                lhs_tag: nil,
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 26,
              ),
              Rule.new(
                id: 5,
                lhs: grammar.find_symbol_by_s_value!("pair_number_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number"),
                ],
                lhs_tag: nil,
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 26,
              ),
              Rule.new(
                id: 6,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("pair_number_number"),
                ],
                lhs_tag: nil,
                token_code: nil,
                nullable: false,
                precedence_sym: nil,
                lineno: 26,
              ),
            ])
          end
        end

        context "with action" do
          let(:path) { "parameterized/user_defined/with_action.y" }

          it "expands parameterized rules" do
            expect(grammar.nterms.sort_by(&:number)).to match_symbols([
              Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 0, nullable: false),
              Sym.new(id: Sym::Id.new(name: "pair_number_string", kind: :ident), alias_name: nil, number: 7, tag: nil, term: false, token_id: 1, nullable: false),
              Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 8, tag: nil, term: false, token_id: 2, nullable: false),
            ])

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("program"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 24,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("pair_number_string"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number"),
                  grammar.find_symbol_by_number!(5),
                  grammar.find_symbol_by_s_value!("string")
                ],
                lhs_tag: nil,
                token_code: T::UserCode.new(s_value: " printf(\"(%d, %d)\\n\", $1, $2); "),
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("string"),
                lineno: 24,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("pair_number_string"),
                ],
                lhs_tag: nil,
                token_code: T::UserCode.new(s_value: " printf(\"pair odd even\\n\"); "),
                nullable: false,
                precedence_sym: nil,
                lineno: 24,
              ),
            ])
          end

          context "with named references" do
            let(:path) { "parameterized/user_defined/with_action_and_named_references.y" }

            it "expands parameterized rules" do
              expect(grammar.nterms.sort_by(&:number)).to match_symbols([
                Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 5, tag: nil, term: false, token_id: 0, nullable: false),
                Sym.new(id: Sym::Id.new(name: "sum_number_number", kind: :ident), alias_name: nil, number: 6, tag: T::Tag.new(s_value: "<i>"), term: false, token_id: 1, nullable: false),
                Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 7, tag: nil, term: false, token_id: 2, nullable: false),
              ])

              expect(grammar.rules).to eq([
                Rule.new(
                  id: 0,
                  lhs: grammar.find_symbol_by_s_value!("$accept"),
                  rhs: [
                    grammar.find_symbol_by_s_value!("program"),
                    grammar.find_symbol_by_s_value!("YYEOF"),
                  ],
                  token_code: nil,
                  nullable: false,
                  precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                  lineno: 22,
                ),
                Rule.new(
                  id: 1,
                  lhs: grammar.find_symbol_by_s_value!("sum_number_number"),
                  rhs: [
                    grammar.find_symbol_by_s_value!("number"),
                    grammar.find_symbol_by_s_value!("'+'"),
                    grammar.find_symbol_by_s_value!("number")
                  ],
                  lhs_tag: T::Tag.new(s_value: "<i>"),
                  token_code: T::UserCode.new(s_value: " $$ = $summand + $addend; "),
                  nullable: false,
                  precedence_sym: grammar.find_symbol_by_s_value!("number"),
                  lineno: 22,
                ),
                Rule.new(
                  id: 2,
                  lhs: grammar.find_symbol_by_s_value!("program"),
                  rhs: [
                    grammar.find_symbol_by_s_value!("sum_number_number"),
                  ],
                  lhs_tag: nil,
                  token_code: T::UserCode.new(s_value: " printf(\"sum number\\n\"); "),
                  nullable: false,
                  precedence_sym: nil,
                  lineno: 22,
                ),
              ])
            end
          end
        end

        context "when nested rules" do
          let(:path) { "parameterized/user_defined/nested_rules.y" }

          it "expands parameterized rules" do
            expect(grammar.nterms.sort_by(&:number)).to match_symbols([
              Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 4, tag: nil, term: false, token_id: 0, nullable: false),
              Sym.new(id: Sym::Id.new(name: "option_number", kind: :ident), alias_name: nil, number: 5, tag: nil, term: false, token_id: 1, nullable: true),
              Sym.new(id: Sym::Id.new(name: "nested_option_number", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 2, nullable: true),
              Sym.new(id: Sym::Id.new(name: "nested_nested_option_number", kind: :ident), alias_name: nil, number: 7, tag: nil, term: false, token_id: 3, nullable: true),
              Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 8, tag: nil, term: false, token_id: 4, nullable: true),
            ])

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("program"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 31,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("option_number"),
                rhs: [],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 31,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("nested_option_number"),
                rhs: [],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 31,
              ),
              Rule.new(
                id: 3,
                lhs: grammar.find_symbol_by_s_value!("nested_nested_option_number"),
                rhs: [],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 31,
              ),
              Rule.new(
                id: 4,
                lhs: grammar.find_symbol_by_s_value!("nested_nested_option_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number")
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 31,
              ),
              Rule.new(
                id: 5,
                lhs: grammar.find_symbol_by_s_value!("nested_option_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("nested_nested_option_number")
                ],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 31,
              ),
              Rule.new(
                id: 6,
                lhs: grammar.find_symbol_by_s_value!("option_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("nested_option_number")
                ],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 31,
              ),
              Rule.new(
                id: 7,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("option_number")
                ],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 31,
              ),
            ])
          end
        end

        context "when nested rules with tag" do
          let(:path) { "parameterized/user_defined/nested_rules_with_tag.y" }

          it "expands parameterized rules" do
            expect(grammar.nterms.sort_by(&:number)).to match_symbols([
              Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 4, tag: nil, term: false, token_id: 0, nullable: false),
              Sym.new(id: Sym::Id.new(name: "option_number", kind: :ident), alias_name: nil, number: 5, tag: T::Tag.new(s_value: "<i>"), term: false, token_id: 1, nullable: true),
              Sym.new(id: Sym::Id.new(name: "nested_option_number", kind: :ident), alias_name: nil, number: 6, tag: T::Tag.new(s_value: "<i>"), term: false, token_id: 2, nullable: true),
              Sym.new(id: Sym::Id.new(name: "nested_nested_option_number", kind: :ident), alias_name: nil, number: 7, tag: T::Tag.new(s_value: "<i>"), term: false, token_id: 3, nullable: true),
              Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 8, tag: nil, term: false, token_id: 4, nullable: true),
            ])

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("program"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 31,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("option_number"),
                rhs: [],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 31,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("nested_option_number"),
                rhs: [],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 31,
              ),
              Rule.new(
                id: 3,
                lhs: grammar.find_symbol_by_s_value!("nested_nested_option_number"),
                rhs: [],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 31,
              ),
              Rule.new(
                id: 4,
                lhs: grammar.find_symbol_by_s_value!("nested_nested_option_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number")
                ],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 31,
              ),
              Rule.new(
                id: 5,
                lhs: grammar.find_symbol_by_s_value!("nested_option_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("nested_nested_option_number")
                ],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 31,
              ),
              Rule.new(
                id: 6,
                lhs: grammar.find_symbol_by_s_value!("option_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("nested_option_number")
                ],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 31,
              ),
              Rule.new(
                id: 7,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("option_number")
                ],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 31,
              ),
            ])
          end
        end

        context "when nested rules with symbols and parameterized rules suffix" do
          let(:path) { "parameterized/user_defined/nested_rules_symbols.y" }

          it "expands parameterized rules" do
            expect(grammar.nterms.sort_by(&:number)).to match_symbols([
              Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 5, tag: nil, term: false, token_id: 0, nullable: false),
              Sym.new(id: Sym::Id.new(name: "with_word_seps_string", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 1, nullable: true),
              Sym.new(id: Sym::Id.new(name: "nonempty_list_' '", kind: :ident), alias_name: nil, number: 7, tag: nil, term: false, token_id: 2, nullable: false),
              Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 8, tag: nil, term: false, token_id: 3, nullable: true)
            ])

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("program"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 23,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("with_word_seps_string"),
                rhs: [],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 23,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("nonempty_list_' '"),
                rhs: [
                  grammar.find_symbol_by_s_value!("' '")
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("' '"),
                lineno: 23,
              ),
              Rule.new(
                id: 3,
                lhs: grammar.find_symbol_by_s_value!("nonempty_list_' '"),
                rhs: [
                  grammar.find_symbol_by_s_value!("nonempty_list_' '"),
                  grammar.find_symbol_by_s_value!("' '")
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("' '"),
                lineno: 23,
              ),
              Rule.new(
                id: 4,
                lhs: grammar.find_symbol_by_s_value!("with_word_seps_string"),
                rhs: [
                  grammar.find_symbol_by_s_value!("string"),
                  grammar.find_symbol_by_s_value!("nonempty_list_' '")
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("string"),
                lineno: 23,
              ),
              Rule.new(
                id: 5,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("with_word_seps_string")
                ],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 23,
              ),
            ])
          end
        end

        context "when nested multi arguments rules" do
          let(:path) { "parameterized/user_defined/nested_rules_multi_arguments.y" }

          it "expands parameterized rules" do
            expect(grammar.nterms.sort_by(&:number)).to match_symbols([
              Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 5, tag: nil, term: false, token_id: 0, nullable: false),
              Sym.new(id: Sym::Id.new(name: "multi_option_number_string", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 1, nullable: true),
              Sym.new(id: Sym::Id.new(name: "nested_multi_option_number", kind: :ident), alias_name: nil, number: 7, tag: nil, term: false, token_id: 2, nullable: true),
              Sym.new(id: Sym::Id.new(name: "nested_multi_option_string", kind: :ident), alias_name: nil, number: 8, tag: nil, term: false, token_id: 3, nullable: true),
              Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 9, tag: nil, term: false, token_id: 4, nullable: true)
            ])

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("program"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 30,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("multi_option_number_string"),
                rhs: [],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 30,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("nested_multi_option_number"),
                rhs: [],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 30,
              ),
              Rule.new(
                id: 3,
                lhs: grammar.find_symbol_by_s_value!("nested_multi_option_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number")
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 30,
              ),
              Rule.new(
                id: 4,
                lhs: grammar.find_symbol_by_s_value!("multi_option_number_string"),
                rhs: [
                  grammar.find_symbol_by_s_value!("nested_multi_option_number")
                ],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 30,
              ),
              Rule.new(
                id: 5,
                lhs: grammar.find_symbol_by_s_value!("nested_multi_option_string"),
                rhs: [],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 30,
              ),
              Rule.new(
                id: 6,
                lhs: grammar.find_symbol_by_s_value!("nested_multi_option_string"),
                rhs: [
                  grammar.find_symbol_by_s_value!("string")
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("string"),
                lineno: 30,
              ),
              Rule.new(
                id: 7,
                lhs: grammar.find_symbol_by_s_value!("multi_option_number_string"),
                rhs: [
                  grammar.find_symbol_by_s_value!("nested_multi_option_string"),
                  grammar.find_symbol_by_s_value!("number")
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 30,
              ),
              Rule.new(
                id: 8,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("multi_option_number_string")
                ],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 30,
              ),
            ])
          end
        end

        context "when nested rules in rhs" do
          let(:path) { "parameterized/user_defined/nested_rules_in_rhs.y" }

          it "expands parameterized rules" do
            expect(grammar.nterms.sort_by(&:number)).to match_symbols([
              Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 4, tag: nil, term: false, token_id: 0, nullable: false),
              Sym.new(id: Sym::Id.new(name: "option_constant_number", kind: :ident), alias_name: nil, number: 5, tag: nil, term: false, token_id: 1, nullable: true),
              Sym.new(id: Sym::Id.new(name: "constant_number", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 2, nullable: false),
              Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 7, tag: nil, term: false, token_id: 3, nullable: true),
            ])

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("program"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 25,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("option_constant_number"),
                rhs: [],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 25,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("constant_number"),
                rhs: [grammar.find_symbol_by_s_value!("number")],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 25,
              ),
              Rule.new(
                id: 3,
                lhs: grammar.find_symbol_by_s_value!("option_constant_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("constant_number"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: nil,
                lineno: 25,
              ),
              Rule.new(
                id: 4,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("option_constant_number")
                ],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 25,
              ),
            ])
          end
        end

        context "when nested rules with suffixes and tags" do
          let(:path) { "parameterized/user_defined/nested_rules_with_suffixes_and_tags.y" }

          it "expands parameterized rules" do
            expect(grammar.nterms.sort_by(&:number)).to match_symbols([
              Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 5, tag: nil, term: false, token_id: 0, nullable: false),
              Sym.new(id: Sym::Id.new(name: "option_number", kind: :ident), alias_name: nil, number: 6, tag: T::Tag.new(s_value: "<i>"), term: false, token_id: 1, nullable: true),
              Sym.new(id: Sym::Id.new(name: "nonempty_list_number", kind: :ident), alias_name: nil, number: 7, tag: T::Tag.new(s_value: "<i>"), term: false, token_id: 2, nullable: false),
              Sym.new(id: Sym::Id.new(name: "list_number", kind: :ident), alias_name: nil, number: 8, tag: T::Tag.new(s_value: "<i>"), term: false, token_id: 3, nullable: true),
              Sym.new(id: Sym::Id.new(name: "suffixes_number", kind: :ident), alias_name: nil, number: 9, tag: T::Tag.new(s_value: "<i>"), term: false, token_id: 4, nullable: false),
              Sym.new(id: Sym::Id.new(name: "option_number_alias", kind: :ident), alias_name: nil, number: 10, tag: T::Tag.new(s_value: "<i>"), term: false, token_id: 5, nullable: true),
              Sym.new(id: Sym::Id.new(name: "nonempty_list_number_alias", kind: :ident), alias_name: nil, number: 11, tag: T::Tag.new(s_value: "<i>"), term: false, token_id: 6, nullable: false),
              Sym.new(id: Sym::Id.new(name: "list_number_alias", kind: :ident), alias_name: nil, number: 12, tag: T::Tag.new(s_value: "<i>"), term: false, token_id: 7, nullable: true),
              Sym.new(id: Sym::Id.new(name: "named_suffixes_number_alias", kind: :ident), alias_name: nil, number: 13, tag: T::Tag.new(s_value: "<i>"), term: false, token_id: 8, nullable: false),
              Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 14, tag: nil, term: false, token_id: 9, nullable: false),
            ])

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("program"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 25,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("option_number"),
                rhs: [],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 25,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("option_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number"),
                ],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 25,
              ),
              Rule.new(
                id: 3,
                lhs: grammar.find_symbol_by_s_value!("nonempty_list_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number"),
                ],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 25,
              ),
              Rule.new(
                id: 4,
                lhs: grammar.find_symbol_by_s_value!("nonempty_list_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("nonempty_list_number"),
                  grammar.find_symbol_by_s_value!("number"),
                ],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 25,
              ),
              Rule.new(
                id: 5,
                lhs: grammar.find_symbol_by_s_value!("list_number"),
                rhs: [],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 25,
              ),
              Rule.new(
                id: 6,
                lhs: grammar.find_symbol_by_s_value!("list_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("list_number"),
                  grammar.find_symbol_by_s_value!("number"),
                ],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 25,
              ),
              Rule.new(
                id: 7,
                lhs: grammar.find_symbol_by_s_value!("suffixes_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("option_number"),
                  grammar.find_symbol_by_s_value!("nonempty_list_number"),
                  grammar.find_symbol_by_s_value!("list_number"),
                ],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: T::UserCode.new(s_value: " $$ = $1 + $2 + $3; "),
                nullable: false,
                precedence_sym: nil,
                lineno: 25,
              ),
              Rule.new(
                id: 8,
                lhs: grammar.find_symbol_by_s_value!("option_number_alias"),
                rhs: [],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 25,
              ),
              Rule.new(
                id: 9,
                lhs: grammar.find_symbol_by_s_value!("option_number_alias"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number_alias"),
                ],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number_alias"),
                lineno: 25,
              ),
              Rule.new(
                id: 10,
                lhs: grammar.find_symbol_by_s_value!("nonempty_list_number_alias"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number_alias"),
                ],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number_alias"),
                lineno: 25,
              ),
              Rule.new(
                id: 11,
                lhs: grammar.find_symbol_by_s_value!("nonempty_list_number_alias"),
                rhs: [
                  grammar.find_symbol_by_s_value!("nonempty_list_number_alias"),
                  grammar.find_symbol_by_s_value!("number_alias"),
                ],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number_alias"),
                lineno: 25,
              ),
              Rule.new(
                id: 12,
                lhs: grammar.find_symbol_by_s_value!("list_number_alias"),
                rhs: [],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 25,
              ),
              Rule.new(
                id: 13,
                lhs: grammar.find_symbol_by_s_value!("list_number_alias"),
                rhs: [
                  grammar.find_symbol_by_s_value!("list_number_alias"),
                  grammar.find_symbol_by_s_value!("number_alias"),
                ],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number_alias"),
                lineno: 25,
              ),
              Rule.new(
                id: 14,
                lhs: grammar.find_symbol_by_s_value!("named_suffixes_number_alias"),
                rhs: [
                  grammar.find_symbol_by_s_value!("option_number_alias"),
                  grammar.find_symbol_by_s_value!("nonempty_list_number_alias"),
                  grammar.find_symbol_by_s_value!("list_number_alias"),
                ],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: T::UserCode.new(s_value: " $$ = $x + $y + $z; "),
                nullable: false,
                precedence_sym: nil,
                lineno: 25,
              ),
              Rule.new(
                id: 15,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("suffixes_number"),
                  grammar.find_symbol_by_s_value!("named_suffixes_number_alias"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: nil,
                lineno: 25,
              ),
            ])
          end
        end

        context "when nested rules in rhs with named ref" do
          let(:path) { "parameterized/user_defined/nested_rules_in_rhs_with_named_ref.y" }

          it "expands parameterized rules" do
            expect(grammar.nterms.sort_by(&:number)).to match_symbols([
              Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 5, tag: nil, term: false, token_id: 0, nullable: false),
              Sym.new(id: Sym::Id.new(name: "option_number", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 1, nullable: true),
              Sym.new(id: Sym::Id.new(name: "pair_number_number", kind: :ident), alias_name: nil, number: 7, tag: T::Tag.new(s_value: "<i>"), term: false, token_id: 2, nullable: false),
              Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 8, tag: nil, term: false, token_id: 3, nullable: false),
            ])

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("program"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 25,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("option_number"),
                rhs: [],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 25,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("option_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 25,
              ),
              Rule.new(
                id: 3,
                lhs: grammar.find_symbol_by_s_value!("pair_number_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("option_number"),
                  grammar.find_symbol_by_s_value!("'+'"),
                  grammar.find_symbol_by_s_value!("option_number"),
                ],
                lhs_tag: T::Tag.new(s_value: "<i>"),
                token_code: T::UserCode.new(s_value: " $$ = $x + $y; "),
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("'+'"),
                lineno: 25,
              ),
              Rule.new(
                id: 4,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("pair_number_number"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: nil,
                lineno: 25,
              ),
            ])
          end
        end

        context "when nested rules in args" do
          let(:path) { "parameterized/user_defined/nested_rules_in_args.y" }

          it "expands parameterized rules" do
            expect(grammar.nterms.sort_by(&:number)).to match_symbols([
              Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 5, tag: nil, term: false, token_id: 0, nullable: false),
              Sym.new(id: Sym::Id.new(name: "f_opt_number", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 1, nullable: true),
              Sym.new(id: Sym::Id.new(name: "args_list_f_opt_number_opt_tail_string_number", kind: :ident), alias_name: nil, number: 7, tag: nil, term: false, token_id: 2, nullable: true),
              Sym.new(id: Sym::Id.new(name: "opt_tail_string", kind: :ident), alias_name: nil, number: 8, tag: nil, term: false, token_id: 3, nullable: true),
              Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 9, tag: nil, term: false, token_id: 4, nullable: true),
            ])

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("program"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 33,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("f_opt_number"),
                rhs: [],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 33,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("f_opt_number"),
                rhs: [grammar.find_symbol_by_s_value!("number")],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 33,
              ),
              Rule.new(
                id: 3,
                lhs: grammar.find_symbol_by_s_value!("args_list_f_opt_number_opt_tail_string_number"),
                rhs: [grammar.find_symbol_by_s_value!("f_opt_number")],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 33,
              ),
              Rule.new(
                id: 4,
                lhs: grammar.find_symbol_by_s_value!("opt_tail_string"),
                rhs: [],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 33,
              ),
              Rule.new(
                id: 5,
                lhs: grammar.find_symbol_by_s_value!("opt_tail_string"),
                rhs: [grammar.find_symbol_by_s_value!("string")],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("string"),
                lineno: 33,
              ),
              Rule.new(
                id: 6,
                lhs: grammar.find_symbol_by_s_value!("args_list_f_opt_number_opt_tail_string_number"),
                rhs: [grammar.find_symbol_by_s_value!("opt_tail_string")],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 33,
              ),
              Rule.new(
                id: 7,
                lhs: grammar.find_symbol_by_s_value!("args_list_f_opt_number_opt_tail_string_number"),
                rhs: [grammar.find_symbol_by_s_value!("number")],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 33,
              ),
              Rule.new(
                id: 8,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("args_list_f_opt_number_opt_tail_string_number"),
                ],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 33,
              ),
            ])
          end
        end

        context "when recursive" do
          let(:path) { "parameterized/user_defined/recursive.y" }

          it "expands parameterized rules" do
            expect(grammar.nterms.sort_by(&:number)).to match_symbols([
              Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 4, tag: nil, term: false, token_id: 0, nullable: false),
              Sym.new(id: Sym::Id.new(name: "list_number", kind: :ident), alias_name: nil, number: 5, tag: nil, term: false, token_id: 1, nullable: true),
              Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 2, nullable: true),
            ])

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("program"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 24,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("list_number"),
                rhs: [],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 24,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("list_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("number"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("number"),
                lineno: 24,
              ),
              Rule.new(
                id: 3,
                lhs: grammar.find_symbol_by_s_value!("list_number"),
                rhs: [
                  grammar.find_symbol_by_s_value!("list_number"),
                ],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 24,
              ),
              Rule.new(
                id: 4,
                lhs: grammar.find_symbol_by_s_value!("program"),
                rhs: [
                  grammar.find_symbol_by_s_value!("list_number"),
                ],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 24,
              ),
            ])
          end
        end
      end

      context 'when error case' do
        context "when invalid argument number" do
          let(:path) { "parameterized/error/invalid_argument_number.y" }

          it "raise an error" do
            expect {grammar}.to raise_error(/Invalid number of arguments\. `list`/)
          end
        end

        context "when invalid rule name" do
          let(:path) { "parameterized/error/invalid_rule_name.y" }

          it "raise an error" do
            expect {grammar}.to raise_error(/Parameterized rule does not exist\. `invalid`/)
          end
        end
      end

      context 'when inline' do
        let(:path) { "inlining/basic.y" }

        it "expands inlining rules" do
          expect(grammar.nterms.sort_by(&:number)).to match_symbols([
            Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 10, tag: nil, term: false, token_id: 0, nullable: false),
            Sym.new(id: Sym::Id.new(name: "expression", kind: :ident), alias_name: nil, number: 11, tag:  T::Tag.new(s_value: "<i>"), term: false, token_id: 1, nullable: false),
          ])

          expect(grammar.rules).to match([
            Rule.new(
              id: 0,
              lhs: grammar.find_symbol_by_s_value!("$accept"),
              rhs: [
                grammar.find_symbol_by_s_value!("expression"),
                grammar.find_symbol_by_s_value!("YYEOF"),
              ],
              token_code: nil,
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
              lineno: 26,
            ),
            Rule.new(
              id: 1,
              lhs: grammar.find_symbol_by_s_value!("expression"),
              rhs: [
                grammar.find_symbol_by_s_value!("NUM"),
              ],
              token_code: nil,
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("NUM"),
              lineno: 26,
            ),
            have_attributes(
              id: 2,
              lhs: grammar.find_symbol_by_s_value!("expression"),
              rhs: [
                grammar.find_symbol_by_s_value!("expression"),
                grammar.find_symbol_by_s_value!("'+'"),
                grammar.find_symbol_by_s_value!("expression"),
              ],
              token_code: have_attributes(s_value: include("yyinline_1.i = 1;", "$$ = $1 + yyinline_1.i + $3;")),
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("'+'"),
              lineno: 27,
            ),
            have_attributes(
              id: 3,
              lhs: grammar.find_symbol_by_s_value!("expression"),
              rhs: [
                grammar.find_symbol_by_s_value!("expression"),
                grammar.find_symbol_by_s_value!("'-'"),
                grammar.find_symbol_by_s_value!("expression"),
              ],
              token_code: have_attributes(s_value: include("yyinline_2.i = 2;", "$$ = $1 + yyinline_2.i + $3;")),
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("'-'"),
              lineno: 27,
            ),
            have_attributes(
              id: 4,
              lhs: grammar.find_symbol_by_s_value!("expression"),
              rhs: [
                grammar.find_symbol_by_s_value!("expression"),
                grammar.find_symbol_by_s_value!("'*'"),
                grammar.find_symbol_by_s_value!("expression"),
              ],
              token_code: have_attributes(s_value: include("yyinline_3.i = 3;", "$$ = $1 + yyinline_3.i + $3;")),
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("'*'"),
              lineno: 27,
            ),
            have_attributes(
              id: 5,
              lhs: grammar.find_symbol_by_s_value!("expression"),
              rhs: [
                grammar.find_symbol_by_s_value!("expression"),
                grammar.find_symbol_by_s_value!("'/'"),
                grammar.find_symbol_by_s_value!("expression"),
              ],
              token_code: have_attributes(s_value: include("yyinline_4.i = 4;", "$$ = $1 + yyinline_4.i + $3;")),
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("'/'"),
              lineno: 27,
            ),
            have_attributes(
              id: 6,
              lhs: grammar.find_symbol_by_s_value!("expression"),
              rhs: [
                grammar.find_symbol_by_s_value!("expression"),
                grammar.find_symbol_by_s_value!("'%'"),
                grammar.find_symbol_by_s_value!("expression"),
              ],
              token_code: have_attributes(s_value: include("yyinline_5.i = 5;", "$$ = $1 - yyinline_5.i - $3;")),
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("'%'"),
              lineno: 28,
            ),
            have_attributes(
              id: 7,
              lhs: grammar.find_symbol_by_s_value!("expression"),
              rhs: [
                grammar.find_symbol_by_s_value!("expression"),
                grammar.find_symbol_by_s_value!("'&'"),
                grammar.find_symbol_by_s_value!("expression"),
              ],
              token_code: have_attributes(s_value: include("yyinline_6.i = 6;", "$$ = $1 - yyinline_6.i - $3;")),
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("'&'"),
              lineno: 28,
            ),
          ])
        end
      end

      context 'when inline is recursive' do
        let(:path) { "recursive_inline.y" }
        let(:y) do
          <<~GRAMMAR
            %rule %inline a : 'x' a | 'y' ;
            %%
            program : a ;
          GRAMMAR
        end

        it "raises an error" do
          expect { Timeout.timeout(1) { grammar } }.to raise_error(Lrama::Grammar::Inline::Validator::RecursiveInlineError, /a -> a/)
        end
      end

      context 'when inline have rhs include parameterized rule' do
        let(:path) { "inlining/rhs_include_parameterized.y" }

        it "expands inlining rules" do
          expect(grammar.nterms.sort_by(&:number)).to match_symbols([
            Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 0, nullable: false),
            Sym.new(id: Sym::Id.new(name: "expression", kind: :ident), alias_name: nil, number: 7, tag:  T::Tag.new(s_value: "<i>"), term: false, token_id: 1, nullable: false),
            Sym.new(id: Sym::Id.new(name: "option_'-'", kind: :ident), alias_name: nil, number: 8, tag:  nil, term: false, token_id: 2, nullable: true),
          ])

          expect(grammar.rules).to match([
            Rule.new(
              id: 0,
              lhs: grammar.find_symbol_by_s_value!("$accept"),
              rhs: [
                grammar.find_symbol_by_s_value!("expression"),
                grammar.find_symbol_by_s_value!("YYEOF"),
              ],
              token_code: nil,
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
              lineno: 24,
            ),
            Rule.new(
              id: 1,
              lhs: grammar.find_symbol_by_s_value!("expression"),
              rhs: [
                grammar.find_symbol_by_s_value!("NUM"),
              ],
              token_code: nil,
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("NUM"),
              lineno: 24,
            ),
            have_attributes(
              id: 2,
              lhs: grammar.find_symbol_by_s_value!("expression"),
              rhs: [
                grammar.find_symbol_by_s_value!("expression"),
                grammar.find_symbol_by_s_value!("'+'"),
                grammar.find_symbol_by_s_value!("expression"),
              ],
              token_code: have_attributes(s_value: include("yyinline_1.i = 1;", "$$ = $1 + yyinline_1.i + $3;")),
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("'+'"),
              lineno: 25,
            ),
            Rule.new(
              id: 3,
              lhs: grammar.find_symbol_by_s_value!("option_'-'"),
              rhs: [],
              token_code: nil,
              nullable: true,
              precedence_sym: nil,
              lineno: 25,
            ),
            Rule.new(
              id: 4,
              lhs: grammar.find_symbol_by_s_value!("option_'-'"),
              rhs: [
                grammar.find_symbol_by_s_value!("'-'"),
              ],
              token_code: nil,
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("'-'"),
              lineno: 25,
            ),
            have_attributes(
              id: 5,
              lhs: grammar.find_symbol_by_s_value!("expression"),
              rhs: [
                grammar.find_symbol_by_s_value!("expression"),
                grammar.find_symbol_by_s_value!("option_'-'"),
                grammar.find_symbol_by_s_value!("'-'"),
                grammar.find_symbol_by_s_value!("expression"),
              ],
              token_code: have_attributes(s_value: include("yyinline_2.i = 2;", "$$ = $1 + yyinline_2.i + $4;")),
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("'-'"),
              lineno: 25,
            ),
          ])
        end
      end

      context 'when inline with parameters' do
        let(:path) { "inlining/with_parameters.y" }

        it "expands inlining rules" do
          expect(grammar.nterms.sort_by(&:number)).to match_symbols([
            Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 0, nullable: false),
            Sym.new(id: Sym::Id.new(name: "expression", kind: :ident), alias_name: nil, number: 7, tag:  T::Tag.new(s_value: "<i>"), term: false, token_id: 1, nullable: false),
          ])

          expect(grammar.rules).to match([
            Rule.new(
              id: 0,
              lhs: grammar.find_symbol_by_s_value!("$accept"),
              rhs: [
                grammar.find_symbol_by_s_value!("expression"),
                grammar.find_symbol_by_s_value!("YYEOF"),
              ],
              token_code: nil,
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
              lineno: 24,
            ),
            Rule.new(
              id: 1,
              lhs: grammar.find_symbol_by_s_value!("expression"),
              rhs: [
                grammar.find_symbol_by_s_value!("NUM"),
              ],
              token_code: nil,
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("NUM"),
              lineno: 24,
            ),
            have_attributes(
              id: 2,
              lhs: grammar.find_symbol_by_s_value!("expression"),
              rhs: [
                grammar.find_symbol_by_s_value!("expression"),
                grammar.find_symbol_by_s_value!("'+'"),
                grammar.find_symbol_by_s_value!("expression"),
              ],
              token_code: have_attributes(s_value: include("yyinline_1.i = 1;", "$$ = $1 + yyinline_1.i + $3;")),
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("'+'"),
              lineno: 25,
            ),
            have_attributes(
              id: 3,
              lhs: grammar.find_symbol_by_s_value!("expression"),
              rhs: [
                grammar.find_symbol_by_s_value!("expression"),
                grammar.find_symbol_by_s_value!("'-'"),
                grammar.find_symbol_by_s_value!("expression"),
              ],
              token_code: have_attributes(s_value: include("yyinline_2.i = 2;", "$$ = $1 + yyinline_2.i + $3;")),
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("'-'"),
              lineno: 25,
            ),
          ])
        end
      end

      context "when parameterized rule's arguments include inline" do
        let(:path) { "inlining/parameterized_args_include_inline.y" }

        it "expands inlining rules" do
          expect(grammar.nterms.sort_by(&:number)).to match_symbols([
            Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident),   alias_name: nil, number: 5, tag: nil, term: false, token_id: 0, nullable: false),
            Sym.new(id: Sym::Id.new(name: "option_op", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 1, nullable: true),
            Sym.new(id: Sym::Id.new(name: "operation", kind: :ident), alias_name: nil, number: 7, tag: nil, term: false, token_id: 2, nullable: true),
          ])

          expect(grammar.rules).to eq([
            Rule.new(
              id: 0,
              lhs: grammar.find_symbol_by_s_value!("$accept"),
              rhs: [
                grammar.find_symbol_by_s_value!("operation"),
                grammar.find_symbol_by_s_value!("YYEOF"),
              ],
              token_code: nil,
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
              lineno: 21,
            ),
            Rule.new(
              id: 1,
              lhs: grammar.find_symbol_by_s_value!("option_op"),
              rhs: [],
              token_code: nil,
              nullable: true,
              precedence_sym: nil,
              lineno: 21,
            ),
            Rule.new(
              id: 2,
              lhs: grammar.find_symbol_by_s_value!("option_op"),
              rhs: [
                grammar.find_symbol_by_s_value!("'+'"),
              ],
              token_code: nil,
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("'+'"),
              lineno: 21,
            ),
            Rule.new(
              id: 3,
              lhs: grammar.find_symbol_by_s_value!("option_op"),
              rhs: [
                grammar.find_symbol_by_s_value!("'-'"),
              ],
              token_code: nil,
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("'-'"),
              lineno: 21,
            ),
            Rule.new(
              id: 4,
              lhs: grammar.find_symbol_by_s_value!("operation"),
              rhs: [
                grammar.find_symbol_by_s_value!("option_op"),
              ],
              token_code: nil,
              nullable: true,
              precedence_sym: nil,
              lineno: 21,
            ),
          ])
        end
      end

      context 'when inlining renumbers semantic value references' do
        let(:path) { "inlining/resolve_index.y" }

        it "expands inlining rules" do
          expect(grammar.nterms.sort_by(&:number)).to match_symbols([
            Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 0, nullable: false),
            Sym.new(id: Sym::Id.new(name: "expression", kind: :ident), alias_name: nil, number: 7, tag:  T::Tag.new(s_value: "<i>"), term: false, token_id: 1, nullable: false),
          ])

          expect(grammar.rules).to match([
            Rule.new(
              id: 0,
              lhs: grammar.find_symbol_by_s_value!("$accept"),
              rhs: [
                grammar.find_symbol_by_s_value!("expression"),
                grammar.find_symbol_by_s_value!("YYEOF"),
              ],
              token_code: nil,
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
              lineno: 24,
            ),
            Rule.new(
              id: 1,
              lhs: grammar.find_symbol_by_s_value!("expression"),
              rhs: [
                grammar.find_symbol_by_s_value!("NUM"),
              ],
              token_code: nil,
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("NUM"),
              lineno: 24,
            ),
            have_attributes(
              id: 2,
              lhs: grammar.find_symbol_by_s_value!("expression"),
              rhs: [
                grammar.find_symbol_by_s_value!("expression"),
                grammar.find_symbol_by_s_value!("'+'"),
                grammar.find_symbol_by_s_value!("expression"),
              ],
              token_code: have_attributes(s_value: include("yyinline_1.i = 1;", "$$ = $1 + yyinline_1.i + $3;")),
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("'+'"),
              lineno: 25,
            ),
            have_attributes(
              id: 3,
              lhs: grammar.find_symbol_by_s_value!("expression"),
              rhs: [
                grammar.find_symbol_by_s_value!("expression"),
                grammar.find_symbol_by_s_value!("'+'"),
                grammar.find_symbol_by_s_value!("'='"),
                grammar.find_symbol_by_s_value!("expression"),
              ],
              token_code: have_attributes(s_value: include("yyinline_2.i = 2;", "$$ = $1 + yyinline_2.i + $4;")),
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("'='"),
              lineno: 25,
            ),
          ])
        end
      end

      context 'when inlining renumbers location references' do
        let(:path) { "inlining/resolve_index_at.y" }

        it "expands inlining rules" do
          expect(grammar.nterms.sort_by(&:number)).to match_symbols([
            Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 0, nullable: false),
            Sym.new(id: Sym::Id.new(name: "expression", kind: :ident), alias_name: nil, number: 7, tag:  T::Tag.new(s_value: "<i>"), term: false, token_id: 1, nullable: false),
          ])

          expect(grammar.rules).to match([
            Rule.new(
              id: 0,
              lhs: grammar.find_symbol_by_s_value!("$accept"),
              rhs: [
                grammar.find_symbol_by_s_value!("expression"),
                grammar.find_symbol_by_s_value!("YYEOF"),
              ],
              token_code: nil,
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
              lineno: 24,
            ),
            Rule.new(
              id: 1,
              lhs: grammar.find_symbol_by_s_value!("expression"),
              rhs: [
                grammar.find_symbol_by_s_value!("NUM"),
              ],
              token_code: nil,
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("NUM"),
              lineno: 24,
            ),
            have_attributes(
              id: 2,
              lhs: grammar.find_symbol_by_s_value!("expression"),
              rhs: [
                grammar.find_symbol_by_s_value!("expression"),
                grammar.find_symbol_by_s_value!("'+'"),
                grammar.find_symbol_by_s_value!("expression"),
              ],
              token_code: have_attributes(s_value: include("yyinline_1.i = 1;", "$$ = @1.first_line + yyinline_1.i + @3.last_line;")),
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("'+'"),
              lineno: 25,
            ),
            have_attributes(
              id: 3,
              lhs: grammar.find_symbol_by_s_value!("expression"),
              rhs: [
                grammar.find_symbol_by_s_value!("expression"),
                grammar.find_symbol_by_s_value!("'+'"),
                grammar.find_symbol_by_s_value!("'='"),
                grammar.find_symbol_by_s_value!("expression"),
              ],
              token_code: have_attributes(s_value: include("yyinline_2.i = 2;", "$$ = @1.first_line + yyinline_2.i + @4.last_line;")),
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("'='"),
              lineno: 25,
            ),
          ])
        end
      end

      context 'when semantic value references appear out of order' do
        let(:path) { "inlining/resolve_index_reverse.y" }

        it "expands inlining rules" do
          expect(grammar.nterms.sort_by(&:number)).to match_symbols([
            Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 6, tag: nil, term: false, token_id: 0, nullable: false),
            Sym.new(id: Sym::Id.new(name: "expression", kind: :ident), alias_name: nil, number: 7, tag:  T::Tag.new(s_value: "<i>"), term: false, token_id: 1, nullable: false),
          ])

          expect(grammar.rules).to match([
            Rule.new(
              id: 0,
              lhs: grammar.find_symbol_by_s_value!("$accept"),
              rhs: [
                grammar.find_symbol_by_s_value!("expression"),
                grammar.find_symbol_by_s_value!("YYEOF"),
              ],
              token_code: nil,
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
              lineno: 24,
            ),
            Rule.new(
              id: 1,
              lhs: grammar.find_symbol_by_s_value!("expression"),
              rhs: [
                grammar.find_symbol_by_s_value!("NUM"),
              ],
              token_code: nil,
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("NUM"),
              lineno: 24,
            ),
            have_attributes(
              id: 2,
              lhs: grammar.find_symbol_by_s_value!("expression"),
              rhs: [
                grammar.find_symbol_by_s_value!("expression"),
                grammar.find_symbol_by_s_value!("'+'"),
                grammar.find_symbol_by_s_value!("expression"),
              ],
              token_code: have_attributes(s_value: include("yyinline_1.i = 1;", "$$ = $3 - yyinline_1.i - $1;")),
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("'+'"),
              lineno: 25,
            ),
            have_attributes(
              id: 3,
              lhs: grammar.find_symbol_by_s_value!("expression"),
              rhs: [
                grammar.find_symbol_by_s_value!("expression"),
                grammar.find_symbol_by_s_value!("'+'"),
                grammar.find_symbol_by_s_value!("'='"),
                grammar.find_symbol_by_s_value!("expression"),
              ],
              token_code: have_attributes(s_value: include("yyinline_2.i = 2;", "$$ = $4 - yyinline_2.i - $1;")),
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("'='"),
              lineno: 25,
            ),
          ])
        end
      end

      it "preserves multibyte text when expanding and renumbering inline references" do
        y = <<~'GRAMMAR'
          %union { int i; }
          %token <i> N
          %type <i> expression
          %rule %inline op <i> : '+' '=' { /* 展開 */ $$ = 42; } ;
          %%
          expression : op N { /* 日本 */ $$ = f($1, $2, @2, $:2); } ;
        GRAMMAR

        grammar = Lrama::Parser.new(y, "parse.y").parse
        grammar.prepare
        grammar.validate!
        rule = grammar.rules.last

        expect(rule.token_code.s_value).to include(
          "/* 展開 */ yyinline_1.i = 42;",
          "/* 日本 */ $$ = f(yyinline_1.i, $3, @3, $:3);"
        )
        expect(rule.translated_code(grammar)).to include(
          "/* 展開 */ yyinline_1.i = 42;",
          "/* 日本 */ (yyval.i) = f(yyinline_1.i, (yyvsp[0].i), (yylsp[0]), (0 - 1));"
        )
      end

      it "renumbers each positional reference once when expanding an inline rule" do
        y = <<~'GRAMMAR'
          %union { int i; }
          %token <i> N
          %type <i> expression

          %rule %inline op <i> : '+' '=' { $$ = escaped("\1"); } ;

          %%

          expression : op N N N N N N N N N
                     { $$ = f($1, $2, $3, $10, @1, @2, @10); }
                     ;
        GRAMMAR

        grammar = Lrama::Parser.new(y, "parse.y").parse
        grammar.prepare
        rule = grammar.rules.last

        expect(rule.token_code.s_value).to include(
          %q{yyinline_1.i = escaped("\1");},
          "$$ = f(yyinline_1.i, $3, $4, $11, yyinline_1_loc, @3, @11);"
        )
      end

      it "requires a tag for an inline value when a union is declared" do
        grammar = Lrama::Parser.new(<<~GRAMMAR, "inline.y").parse
          %union { int i; }
          %rule %inline op : '+' { $$ = 1; } ;
          %%
          expression : op { consume($1); } ;
        GRAMMAR

        expect { grammar.prepare }.to raise_error(RuntimeError, "Tag is not specified for inline rule 'op'")
      end

      it "uses the location default for an actionless single-symbol inline rule" do
        grammar = Lrama::Parser.new(<<~GRAMMAR, "inline.y").parse
          %rule %inline token : '+' ;
          %%
          expression : token { use(@1); } ;
        GRAMMAR
        grammar.prepare
        expect(grammar.rules.last.token_code.s_value).to include(
          "YYLLOC_DEFAULT(yyinline_1_loc, rhs, 1)", "use(yyinline_1_loc);"
        )
      end

      it "runs sibling and nested inline actions in reduction order" do
        grammar = Lrama::Parser.new(<<~GRAMMAR, "inline.y").parse
          %rule %inline inner : 'i' { mark_inner(); } ;
          %rule %inline left : inner { mark_left(); } ;
          %rule %inline right : 'r' { mark_right(); } ;
          %%
          expression : left right { mark_outer(); } ;
        GRAMMAR
        grammar.prepare
        expect(grammar.rules.last.token_code.s_value.scan(/mark_\w+/)).to eq(%w[mark_inner mark_left mark_right mark_outer])
      end

      it "runs an inline action and returns its value through an implicit outer action" do
        grammar = Lrama::Parser.new(<<~GRAMMAR, "inline.y").parse
          %union { int i; }
          %token <i> NUM
          %type <i> expression
          %rule %inline number <i> : NUM { $$ = next($1); } ;
          %%
          expression : number ;
        GRAMMAR
        grammar.prepare
        code = grammar.rules.last.translated_code(grammar)
        expect(code).to include("next((yyvsp[0].i))")
        expect(code).to match(/yyval = yyinline_\d+/)
      end

      it "runs an inline action once when the outer action discards its value" do
        y = <<~GRAMMAR
          %rule %inline op : '+' { record_op(); /* done */ } ;
          %%
          expression : op { finish(); } ;
        GRAMMAR

        grammar = Lrama::Parser.new(y, "parse.y").parse
        grammar.prepare
        code = grammar.rules.last.token_code.s_value
        expect(code.scan("record_op();")).to eq(["record_op();"])
        expect(code.index("record_op();")).to be < code.index("finish();")
      end

      context 'when inline has direct recursion' do
        let(:path) { "inlining/recursive_direct.y" }

        it "raises RecursiveInlineError" do
          expect { grammar }.to raise_error(
            Lrama::Grammar::Inline::Validator::RecursiveInlineError,
            /Recursive inline definition detected/
          )
        end
      end

      context 'when inline has mutual recursion' do
        let(:path) { "inlining/recursive_mutual.y" }

        it "raises RecursiveInlineError" do
          expect { grammar }.to raise_error(
            Lrama::Grammar::Inline::Validator::RecursiveInlineError,
            /Recursive inline definition detected/
          )
        end
      end

      context 'when inline expansion for precedence resolution (Menhir core use case)' do
        let(:path) { "inlining/precedence_test.y" }

        it "expands inline rules and inherits correct precedence from terminals" do
          expect(grammar.rules.size).to eq(4)

          plus_rule = grammar.rules.find do |r|
            r.rhs.any? { |s| s.name == "PLUS" }
          end

          times_rule = grammar.rules.find do |r|
            r.rhs.any? { |s| s.name == "TIMES" }
          end

          expect(plus_rule).not_to be_nil
          expect(plus_rule.precedence_sym.name).to eq("PLUS")

          expect(times_rule).not_to be_nil
          expect(times_rule.precedence_sym.name).to eq("TIMES")
        end
      end

      context 'when a typed inline action returns a function pointer' do
        let(:path) { "inlining/function_pointer.y" }

        it "binds the function pointer for the enclosing action" do
          expect(grammar.rules.size).to eq(4)

          plus_rule = grammar.rules.find do |r|
            r.rhs.any? { |s| s.name == "'+'" }
          end

          times_rule = grammar.rules.find do |r|
            r.rhs.any? { |s| s.name == "'*'" }
          end

          expect(plus_rule).not_to be_nil
          expect(times_rule).not_to be_nil

          expect(plus_rule.token_code.s_value).to include("YYSTYPE yyinline_1")
          expect(plus_rule.token_code.s_value).to include("yyinline_1.fn = add")
          expect(plus_rule.token_code.s_value).to include("$$ = yyinline_1.fn($1, $3)")

          expect(times_rule.token_code.s_value).to include("YYSTYPE yyinline_2")
          expect(times_rule.token_code.s_value).to include("yyinline_2.fn = mul")
          expect(times_rule.token_code.s_value).to include("$$ = yyinline_2.fn($1, $3)")
        end
      end

      context 'when no_inline is true' do
        let(:path) { "inlining/basic.y" }
        let(:grammar) do
          grammar = Lrama::Parser.new(y, path).parse
          stdlib_grammar = Lrama::Parser.new(File.read("lib/lrama/grammar/stdlib.y"), "lib/lrama/grammar/stdlib.y").parse
          grammar.prepend_parameterized_rules(stdlib_grammar.parameterized_rules)
          grammar.no_inline = true
          grammar.prepare
          grammar.validate!
          grammar
        end

        it "treats inline rules as regular non-terminal rules" do
          nterm_names = grammar.nterms.map(&:name)
          expect(nterm_names).to include("op")
          expect(nterm_names).to include("other_op")

          expression_rules = grammar.rules.select { |r| r.lhs.name == "expression" }
          op_referenced = expression_rules.any? do |r|
            r.rhs.any? { |s| s.name == "op" }
          end
          other_op_referenced = expression_rules.any? do |r|
            r.rhs.any? { |s| s.name == "other_op" }
          end
          expect(op_referenced).to be true
          expect(other_op_referenced).to be true
        end

        context "when an inline alternative is empty" do
          let(:y) do
            <<~GRAMMAR
              %rule %inline maybe :
                  %empty
                | 'x' ;
              %%
              program : maybe ;
            GRAMMAR
          end

          it "uses the declaration line for an empty alternative" do
            empty_rule = grammar.rules.find { |rule| rule.lhs.name == "maybe" && rule.rhs.empty? }
            expect(empty_rule.lineno).to eq(1)
          end
        end
      end
    end

    it "; for rules is optional" do
      y = header + <<~INPUT
        %%
        
        program: class
        
        class : keyword_class tSTRING keyword_end { code 1 }
              | error
        
        %%
      INPUT

      grammar = Lrama::Parser.new(y, "parse.y").parse
      grammar.prepare
      grammar.validate!

      _rules = grammar.rule_builders.map {|b| [b.lhs.name, rule_builder_rhs_values(b), b.line] }
      expect(_rules).to eq([
        [
          "program",
          [
            T::Ident.new(s_value: "class")
          ],
          29,
        ],
        [
          "class",
          [
            T::Ident.new(s_value: "keyword_class"),
            T::Ident.new(s_value: "tSTRING"),
            T::Ident.new(s_value: "keyword_end"),
            T::UserCode.new(s_value: " code 1 "),
          ],
          31,
        ],
        [
          "class",
          [
            T::Ident.new(s_value: "error")
          ],
          32,
        ],
      ])
    end

    it "error token" do
      y = header + <<~INPUT
        %%
        
        program: class ;
        
        class : keyword_class tSTRING keyword_end { code 1 }
              | error
              ;
        
        %%
        
      INPUT
      grammar = Lrama::Parser.new(y, "parse.y").parse
      grammar.prepare
      grammar.validate!

      expect(grammar.terms.sort_by(&:number)).to match_symbols([
        Sym.new(id: Sym::Id.new(name: "EOI", kind: :ident),           alias_name: "\"EOI\"",           number:  0, tag: nil,                                   term: true, token_id:   0, nullable: false, precedence: nil),
        Sym.new(id: Sym::Id.new(name: "YYerror", kind: :ident),       alias_name: "error",             number:  1, tag: nil,                                   term: true, token_id: 256, nullable: false, precedence: nil),
        Sym.new(id: Sym::Id.new(name: "YYUNDEF", kind: :ident),       alias_name: "\"invalid token\"", number:  2, tag: nil,                                   term: true, token_id: 257, nullable: false, precedence: nil),
        Sym.new(id: Sym::Id.new(name: "keyword_class", kind: :ident), alias_name: nil,                 number:  3, tag: T::Tag.new(s_value: "<i>"),   term: true, token_id: 258, nullable: false, precedence: nil),
        Sym.new(id: Sym::Id.new(name: "tNUMBER", kind: :ident),       alias_name: nil,                 number:  4, tag: T::Tag.new(s_value: "<l>"),   term: true, token_id: 259, nullable: false, precedence: nil),
        Sym.new(id: Sym::Id.new(name: "tSTRING", kind: :ident),       alias_name: nil,                 number:  5, tag: T::Tag.new(s_value: "<str>"), term: true, token_id: 260, nullable: false, precedence: nil),
        Sym.new(id: Sym::Id.new(name: "keyword_end", kind: :ident),   alias_name: "\"end\"",           number:  6, tag: T::Tag.new(s_value: "<i>"),   term: true, token_id: 261, nullable: false, precedence: nil),
        Sym.new(id: Sym::Id.new(name: "tPLUS", kind: :ident),         alias_name: "\"+\"",             number:  7, tag: nil,                                   term: true, token_id: 262, nullable: false, precedence: Precedence.new(type: :left,     symbol: nil, precedence: 1, lineno: nil)),
        Sym.new(id: Sym::Id.new(name: "tMINUS", kind: :ident),        alias_name: "\"-\"",             number:  8, tag: nil,                                   term: true, token_id: 263, nullable: false, precedence: Precedence.new(type: :left,     symbol: nil, precedence: 1, lineno: nil)),
        Sym.new(id: Sym::Id.new(name: "tEQ", kind: :ident),           alias_name: "\"=\"",             number:  9, tag: nil,                                   term: true, token_id: 264, nullable: false, precedence: Precedence.new(type: :right,    symbol: nil, precedence: 2, lineno: nil)),
        Sym.new(id: Sym::Id.new(name: "tEQEQ", kind: :ident),         alias_name: "\"==\"",            number: 10, tag: nil,                                   term: true, token_id: 265, nullable: false, precedence: Precedence.new(type: :nonassoc, symbol: nil, precedence: 0, lineno: nil)),
      ])
      _rules = grammar.rule_builders.map {|b| [b.lhs.name, rule_builder_rhs_values(b), b.line] }
      expect(_rules).to eq([
        [
          "program",
          [
            T::Ident.new(s_value: "class")
          ],
          29,
        ],
        [
          "class",
          [
            T::Ident.new(s_value: "keyword_class"),
            T::Ident.new(s_value: "tSTRING"),
            T::Ident.new(s_value: "keyword_end"),
            T::UserCode.new(s_value: " code 1 "),
          ],
          31,
        ],
        [
          "class",
          [
            T::Ident.new(s_value: "error")
          ],
          32,
        ],
      ])
    end

    it "action in the middle of RHS" do
      y = header + <<~INPUT
        %%
        
        program: class ;
        
        class : keyword_class { code 1 }<l> tSTRING { code 2 } keyword_end { code 3 }
              | keyword_class tSTRING keyword_end { code 4 }
              ;
        
        %%
        
      INPUT
      grammar = Lrama::Parser.new(y, "parse.y").parse
      grammar.prepare
      grammar.validate!

      expect(grammar.nterms.sort_by(&:number)).to match_symbols([
        Sym.new(id: Sym::Id.new(name: "$accept", kind: :ident), alias_name: nil, number: 11, tag: nil,                        term: false, token_id: 0, nullable: false),
        Sym.new(id: Sym::Id.new(name: "program", kind: :ident), alias_name: nil, number: 12, tag: nil,                        term: false, token_id: 1, nullable: false),
        Sym.new(id: Sym::Id.new(name: "$@1", kind: :ident),     alias_name: nil, number: 13, tag: T::Tag.new(s_value: "<l>"), term: false, token_id: 2, nullable: true),
        Sym.new(id: Sym::Id.new(name: "$@2", kind: :ident),     alias_name: nil, number: 14, tag: nil,                        term: false, token_id: 3, nullable: true),
        Sym.new(id: Sym::Id.new(name: "class", kind: :ident),   alias_name: nil, number: 15, tag: T::Tag.new(s_value: "<i>"), term: false, token_id: 4, nullable: false),
      ])
      expect(grammar.rules).to eq([
        Rule.new(
          id: 0,
          lhs: grammar.find_symbol_by_s_value!("$accept"),
          rhs: [
            grammar.find_symbol_by_s_value!("program"),
            grammar.find_symbol_by_s_value!("EOI"),
          ],
          token_code: nil,
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("EOI"),
          lineno: 29,
        ),
        Rule.new(
          id: 1,
          lhs: grammar.find_symbol_by_s_value!("program"),
          rhs: [
            grammar.find_symbol_by_s_value!("class"),
          ],
          token_code: nil,
          nullable: false,
          precedence_sym: nil,
          lineno: 29,
        ),
        Rule.new(
          id: 2,
          lhs: grammar.find_symbol_by_s_value!("$@1"),
          lhs_tag: T::Tag.new(s_value: "<l>"),
          rhs: [],
          token_code: T::UserCode.new(s_value: " code 1 "),
          position_in_original_rule_rhs: 1,
          nullable: true,
          precedence_sym: nil,
          lineno: 31,
        ),
        Rule.new(
          id: 3,
          lhs: grammar.find_symbol_by_s_value!("$@2"),
          rhs: [],
          token_code: T::UserCode.new(s_value: " code 2 "),
          position_in_original_rule_rhs: 3,
          nullable: true,
          precedence_sym: nil,
          lineno: 31,
        ),
        Rule.new(
          id: 4,
          lhs: grammar.find_symbol_by_s_value!("class"),
          rhs: [
            grammar.find_symbol_by_s_value!("keyword_class"),
            grammar.find_symbol_by_s_value!("$@1"),
            grammar.find_symbol_by_s_value!("tSTRING"),
            grammar.find_symbol_by_s_value!("$@2"),
            grammar.find_symbol_by_s_value!("keyword_end"),
          ],
          token_code: T::UserCode.new(s_value: " code 3 "),
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("keyword_end"),
          lineno: 31,
        ),
        Rule.new(
          id: 5,
          lhs: grammar.find_symbol_by_s_value!("class"),
          rhs: [
            grammar.find_symbol_by_s_value!("keyword_class"),
            grammar.find_symbol_by_s_value!("tSTRING"),
            grammar.find_symbol_by_s_value!("keyword_end"),
          ],
          token_code: T::UserCode.new(s_value: " code 4 "),
          nullable: false,
          precedence_sym: grammar.find_symbol_by_s_value!("keyword_end"),
          lineno: 32,
        ),
      ])
    end

    it "stores epilogue code after the second %%" do
      y = <<~INPUT
        %%

        stmt: %empty ;

        %%
        static int yyerror(void) {
          return 0;
        }
      INPUT

      grammar = Lrama::Parser.new(y, "parse.y").parse
      aux = grammar.instance_variable_get(:@aux)

      expect(aux.epilogue_first_lineno).to eq(6)
      expect(aux.epilogue).to eq((<<~CODE).chomp)

        static int yyerror(void) {
          return 0;
        }
      CODE
    end

    describe "valid prec" do
      it "uses the same character terminal for %prec and a later rule" do
        grammar = Lrama::Pipeline.new.build_grammar(<<~GRAMMAR, "prec.y")
          %%
          e: e '+' e %prec '*' | 'n' | e '*' e;
        GRAMMAR

        expect(grammar.rules[1].precedence_sym).to equal(grammar.rules.last.rhs[1])
      end

      it "accepts a character introduced by %prec in a parameterized rule" do
        grammar = Lrama::Pipeline.new.build_grammar(<<~GRAMMAR, "prec.y")
          %rule item(X): X %prec '*';
          %%
          start: item('n');
        GRAMMAR

        expect(grammar.rules[1].precedence_sym.token_id).to eq(42)
      end

      it "does not raises error if ident appears after %prec, unless it is intermediate" do
        y = header + <<~INPUT
          %%
          
          program: class ;
          
          class : %prec tPLUS keyword_class tSTRING keyword_end { code 1 }
                | keyword_class tSTRING keyword_end %prec tMINUS { code 2 }
                ;
          
          %%
          
        INPUT

        parser = Lrama::Parser.new(y, "parse.y")

        expect { parser.parse }.not_to raise_error
      end

      it "does not raises error if char appears after %prec, unless it is intermediate" do
        y = header + <<~INPUT
          %%
          
          program: class ;
          
          class : %prec "=" keyword_class tSTRING '!' keyword_end { code 1 }
                | keyword_class tSTRING keyword_end %prec "=" { code 2 }
                ;
          
          %%
          
        INPUT

        parser = Lrama::Parser.new(y, "parse.y")

        expect { parser.parse }.not_to raise_error
      end

      it "does not raises error if %prec with %empty" do
        y = header + <<~INPUT
          %%
          
          program: class ;
          
          class : %prec tPLUS %empty { code 1 }
                | %empty %prec tMINUS { code 2 }
                ;
          %%
          
        INPUT

        parser = Lrama::Parser.new(y, "parse.y")

        expect { parser.parse }.not_to raise_error
      end
    end

    describe "invalid prec" do
      it "raises error if code exists after %prec" do
        y = header + <<~INPUT
          %%
          
          program: class ;
          
          class : keyword_class { code 4 } tSTRING '?' keyword_end %prec tEQ { code 5 } { code 6 }
                ;
          
          %%
          
        INPUT

        parser = Lrama::Parser.new(y, "parse.y")

        expect { parser.parse }.to raise_error(ParseError, <<~ERROR)
          parse.y:31:78: multiple User_code after %prec
            31 | class : keyword_class { code 4 } tSTRING '?' keyword_end %prec tEQ { code 5 } { code 6 }
               |                                                                               ^
        ERROR
      end

      it "raises error if ident appears after %prec, and it is intermediate" do
        y = header + <<~INPUT
          %%
          
          program: class ;
          
          class : keyword_class %prec tPLUS keyword_end { code 1 }
                ;
          %%
          
        INPUT

        parser = Lrama::Parser.new(y, "parse.y")

        expect { parser.parse }.to raise_error(ParseError, <<~ERROR)
          parse.y:31:34: intermediate %prec in a rule
            31 | class : keyword_class %prec tPLUS keyword_end { code 1 }
               |                                   ^~~~~~~~~~~
        ERROR
      end

      it "raises error if char appears after %prec, and it is intermediate" do
        y = header + <<~INPUT
          %%
          
          program: class ;
          
          class : keyword_class %prec "=" keyword_end { code 1 }
                ;
          %%
          
        INPUT

        parser = Lrama::Parser.new(y, "parse.y")

        expect { parser.parse }.to raise_error(ParseError, <<~ERROR)
          parse.y:31:32: intermediate %prec in a rule
            31 | class : keyword_class %prec "=" keyword_end { code 1 }
               |                                 ^~~~~~~~~~~
        ERROR
      end

      it "raises error if multiple %prec in a rule" do
        y = header + <<~INPUT
          %%
          
          program: class ;
          
          class : keyword_class %prec tPLUS %prec tMINUS keyword_end { code 1 }
                ;
          %%
          
        INPUT

        parser = Lrama::Parser.new(y, "parse.y")

        expect { parser.parse }.to raise_error(ParseError, <<~ERROR)
          parse.y:31:40: multiple %prec in a rule
            31 | class : keyword_class %prec tPLUS %prec tMINUS keyword_end { code 1 }
               |                                         ^~~~~~
        ERROR
      end
    end

    describe "%prec in rule definitions" do
      ["%rule", "%rule %inline"].each do |directive|
        context "with #{directive}" do
          [
            ["X %prec P %prec Q", /multiple %prec in a rule/],
            ["%prec P X %prec Q", /multiple %prec in a rule/],
            ["X %prec P X", /intermediate %prec in a rule/],
            ["X %prec P { first; } { second; }", /multiple User_code after %prec/],
          ].each do |rhs, error|
            it "rejects #{rhs}" do
              y = <<~INPUT
                %token A P Q
                #{directive} item(X): #{rhs};
                %%
                program: item(A);
              INPUT

              parser = Lrama::Parser.new(y, "parse.y")

              expect { parser.parse }.to raise_error(ParseError, error)
            end
          end

          it "allows one %prec per alternative and resets the state between rules" do
            y = <<~INPUT
              %token A P Q
              #{directive} item(X): %prec P X { first; }
                                 | X %prec Q { second; };
              #{directive} other(X): X %prec P { third; };
              %%
              program: item(A) other(A) %prec Q { last; };
            INPUT

            parser = Lrama::Parser.new(y, "parse.y")

            expect { parser.parse }.not_to raise_error
          end
        end
      end
    end

    describe "\" in user code" do
      it do
        y = header + <<~INPUT
          %%
          
          program: class ;
          
          class : keyword_class
                  {
                      func("}");
                  }
                ;
          
          %%
        INPUT
        grammar = Lrama::Parser.new(y, "parse.y").parse
        grammar.prepare
        grammar.validate!
        codes = grammar.rules.map(&:token_code).compact

        expect(codes.count).to eq(1)
        expect(codes[0].s_value).to eq(<<-STR.chomp)

            func("}");
        
        STR
      end
    end

    describe "' in user code" do
      it do
        y = header + <<~INPUT
          %%
          
          program: class ;
          
          class : keyword_class
                  {
                      func('}');
                  }
                ;
          
          %%
        INPUT
        grammar = Lrama::Parser.new(y, "parse.y").parse
        grammar.prepare
        grammar.validate!
        codes = grammar.rules.map(&:token_code).compact

        expect(codes.count).to eq(1)
        expect(codes[0].s_value).to eq(<<-STR.chomp)

            func('}');
        
        STR
      end
    end

    describe "symbol number" do
      it "is not duplicated" do
        y = <<~INPUT
          %{
          // Prologue
          %}
          
          %union {
              int i;
              long l;
              char *str;
          }
          
          %token EOI 0 "EOI"
          %token <i> keyword_class
          %token <l> tNUMBER 6
          %token <str> tSTRING
          %token <i> keyword_end "end"
          %token tPLUS  "+"
          %token tMINUS "-"
          %token tEQ    "="
          %token tEQEQ  "=="
          
          %%
          
          program: class ;
          
          class : keyword_class tSTRING keyword_end { code 1 }
                ;
          
          %%
          
        INPUT
        grammar = Lrama::Parser.new(y, "parse.y").parse
        grammar.prepare
        grammar.validate!

        expect(grammar.terms.sort_by(&:number)).to match_symbols([
          Sym.new(id: Sym::Id.new(name: "EOI", kind: :ident),           alias_name: "\"EOI\"",           number:  0, tag: nil,                                   term: true, token_id:   0, nullable: false),
          Sym.new(id: Sym::Id.new(name: "YYerror", kind: :ident),       alias_name: "error",             number:  1, tag: nil,                                   term: true, token_id: 256, nullable: false),
          Sym.new(id: Sym::Id.new(name: "YYUNDEF", kind: :ident),       alias_name: "\"invalid token\"", number:  2, tag: nil,                                   term: true, token_id: 257, nullable: false),
          Sym.new(id: Sym::Id.new(name: "keyword_class", kind: :ident), alias_name: nil,                 number:  3, tag: T::Tag.new(s_value: "<i>"),   term: true, token_id: 258, nullable: false),
          Sym.new(id: Sym::Id.new(name: "tNUMBER", kind: :ident),       alias_name: nil,                 number:  4, tag: T::Tag.new(s_value: "<l>"),   term: true, token_id:   6, nullable: false),
          Sym.new(id: Sym::Id.new(name: "tSTRING", kind: :ident),       alias_name: nil,                 number:  5, tag: T::Tag.new(s_value: "<str>"), term: true, token_id: 259, nullable: false),
          Sym.new(id: Sym::Id.new(name: "keyword_end", kind: :ident),   alias_name: "\"end\"",           number:  6, tag: T::Tag.new(s_value: "<i>"),   term: true, token_id: 260, nullable: false),
          Sym.new(id: Sym::Id.new(name: "tPLUS", kind: :ident),         alias_name: "\"+\"",             number:  7, tag: nil,                                   term: true, token_id: 261, nullable: false),
          Sym.new(id: Sym::Id.new(name: "tMINUS", kind: :ident),        alias_name: "\"-\"",             number:  8, tag: nil,                                   term: true, token_id: 262, nullable: false),
          Sym.new(id: Sym::Id.new(name: "tEQ", kind: :ident),           alias_name: "\"=\"",             number:  9, tag: nil,                                   term: true, token_id: 263, nullable: false),
          Sym.new(id: Sym::Id.new(name: "tEQEQ", kind: :ident),         alias_name: "\"==\"",            number: 10, tag: nil,                                   term: true, token_id: 264, nullable: false),
        ])
      end

      it "tokens after precedence declarations have greater number than tokens defined by precedence declarations" do
        y = <<~INPUT
          %{
          // Prologue
          %}
          
          %union {
              int i;
              long l;
              char *str;
          }
          
          %token EOI 0 "EOI"
          %token <i> keyword_class
          %token <str> tSTRING
          %token <i> keyword_end "end"
          %token tEQ    "="
          
          %left '&'
          
          %token tEQEQ  "=="
          
          %%
          
          program: class ;
          
          class : keyword_class tSTRING keyword_end { code 1 }
                ;
          
          %%
          
        INPUT
        grammar = Lrama::Parser.new(y, "parse.y").parse
        grammar.prepare
        grammar.validate!

        expect(grammar.terms.sort_by(&:number)).to match_symbols([
          Sym.new(id: Sym::Id.new(name: "EOI", kind: :ident),           alias_name: "\"EOI\"",           number: 0, tag: nil,                                   term: true, token_id:   0, nullable: false, precedence: nil),
          Sym.new(id: Sym::Id.new(name: "YYerror", kind: :ident),       alias_name: "error",             number: 1, tag: nil,                                   term: true, token_id: 256, nullable: false, precedence: nil),
          Sym.new(id: Sym::Id.new(name: "YYUNDEF", kind: :ident),       alias_name: "\"invalid token\"", number: 2, tag: nil,                                   term: true, token_id: 257, nullable: false, precedence: nil),
          Sym.new(id: Sym::Id.new(name: "keyword_class", kind: :ident), alias_name: nil,                 number: 3, tag: T::Tag.new(s_value: "<i>"),   term: true, token_id: 258, nullable: false, precedence: nil),
          Sym.new(id: Sym::Id.new(name: "tSTRING", kind: :ident),       alias_name: nil,                 number: 4, tag: T::Tag.new(s_value: "<str>"), term: true, token_id: 259, nullable: false, precedence: nil),
          Sym.new(id: Sym::Id.new(name: "keyword_end", kind: :ident),   alias_name: "\"end\"",           number: 5, tag: T::Tag.new(s_value: "<i>"),   term: true, token_id: 260, nullable: false, precedence: nil),
          Sym.new(id: Sym::Id.new(name: "tEQ", kind: :ident),           alias_name: "\"=\"",             number: 6, tag: nil,                                   term: true, token_id: 261, nullable: false, precedence: nil),
          Sym.new(id: Sym::Id.new(name: "'&'", kind: :char),           alias_name: nil,                 number: 7, tag: nil,                                   term: true, token_id:  38, nullable: false, precedence: Precedence.new(type: :left, symbol: nil, precedence: 0, lineno: nil)),
          Sym.new(id: Sym::Id.new(name: "tEQEQ", kind: :ident),         alias_name: "\"==\"",            number: 8, tag: nil,                                   term: true, token_id: 262, nullable: false, precedence: nil),
        ])
      end
    end

    describe "user codes" do
      describe "" do
        it "is not duplicated" do
          y = <<~INPUT
            %{
            // Prologue
            %}
            
            %union {
                int i;
            }
            
            %token EOI 0 "EOI"
            %token tLAMBDA tARGS tBODY
            
            %%
            
            program: lambda ;
            
            lambda: tLAMBDA
                      { $<i>1 = 1; $<i>$ = 2; }
                      { $<i>$ = 3; }
                      { $<i>$ = 4; }
                    tARGS
                      { 5; }
                    tBODY
                      { $<i>2; $<i>3; $<i>5; $<i>7; $<i>$ = 1; }
                    ;
            %%
          INPUT
          grammar = Lrama::Parser.new(y, "parse.y").parse
          grammar.prepare
          grammar.validate!

          expect(grammar.rules).to eq([
            Rule.new(
              id: 0,
              lhs: grammar.find_symbol_by_s_value!("$accept"),
              rhs: [
                grammar.find_symbol_by_s_value!("program"),
                grammar.find_symbol_by_s_value!("EOI"),
              ],
              token_code: nil,
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("EOI"),
              lineno: 14,
            ),
            Rule.new(
              id: 1,
              lhs: grammar.find_symbol_by_s_value!("program"),
              rhs: [
                grammar.find_symbol_by_s_value!("lambda"),
              ],
              token_code: nil,
              nullable: false,
              precedence_sym: nil,
              lineno: 14,
            ),
            Rule.new(
              id: 2,
              lhs: grammar.find_symbol_by_s_value!("@1"),
              rhs: [],
              token_code: T::UserCode.new(s_value: " $<i>1 = 1; $<i>$ = 2; "),
              position_in_original_rule_rhs: 1,
              nullable: true,
              precedence_sym: nil,
              lineno: 17,
            ),
            Rule.new(
              id: 3,
              lhs: grammar.find_symbol_by_s_value!("@2"),
              rhs: [],
              token_code: T::UserCode.new(s_value: " $<i>$ = 3; "),
              position_in_original_rule_rhs: 2,
              nullable: true,
              precedence_sym: nil,
              lineno: 18,
            ),
            Rule.new(
              id: 4,
              lhs: grammar.find_symbol_by_s_value!("$@3"),
              rhs: [],
              token_code: T::UserCode.new(s_value: " $<i>$ = 4; "),
              position_in_original_rule_rhs: 3,
              nullable: true,
              precedence_sym: nil,
              lineno: 19,
            ),
            Rule.new(
              id: 5,
              lhs: grammar.find_symbol_by_s_value!("$@4"),
              rhs: [],
              token_code: T::UserCode.new(s_value: " 5; "),
              position_in_original_rule_rhs: 5,
              nullable: true,
              precedence_sym: nil,
              lineno: 21,
            ),
            Rule.new(
              id: 6,
              lhs: grammar.find_symbol_by_s_value!("lambda"),
              rhs: [
                grammar.find_symbol_by_s_value!("tLAMBDA"),
                grammar.find_symbol_by_s_value!("@1"),
                grammar.find_symbol_by_s_value!("@2"),
                grammar.find_symbol_by_s_value!("$@3"),
                grammar.find_symbol_by_s_value!("tARGS"),
                grammar.find_symbol_by_s_value!("$@4"),
                grammar.find_symbol_by_s_value!("tBODY"),
              ],
              token_code: T::UserCode.new(s_value: " $<i>2; $<i>3; $<i>5; $<i>7; $<i>$ = 1; "),
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("tBODY"),
              lineno: 16,
            ),
          ])
        end

        it "can parse action with %empty" do
          y = <<~INPUT
            %{
            // Prologue
            %}
            
            %union {
                int i;
            }
            
            %token EOI 0 "EOI"
            %type <int> emp
            
            %%
            
            program: emp ;
            
            emp: /* none */
                  { $$; }
               | %empty
                  { @$; }
               | %empty
                  { @0; }
               ;
            %%
          INPUT
          grammar = Lrama::Parser.new(y, "parse.y").parse
          grammar.prepare
          grammar.validate!

          expect(grammar.rules).to eq([
            Rule.new(
              id: 0,
              lhs: grammar.find_symbol_by_s_value!("$accept"),
              rhs: [
                grammar.find_symbol_by_s_value!("program"),
                grammar.find_symbol_by_s_value!("EOI"),
              ],
              token_code: nil,
              nullable: false,
              precedence_sym: grammar.find_symbol_by_s_value!("EOI"),
              lineno: 14,
            ),
            Rule.new(
              id: 1,
              lhs: grammar.find_symbol_by_s_value!("program"),
              rhs: [
                grammar.find_symbol_by_s_value!("emp"),
              ],
              token_code: nil,
              nullable: true,
              precedence_sym: nil,
              lineno: 14,
            ),
            Rule.new(
              id: 2,
              lhs: grammar.find_symbol_by_s_value!("emp"),
              rhs: [
              ],
              token_code: T::UserCode.new(s_value: " $$; "),
              nullable: true,
              precedence_sym: nil,
              lineno: 17,
            ),
            Rule.new(
              id: 3,
              lhs: grammar.find_symbol_by_s_value!("emp"),
              rhs: [
              ],
              token_code: T::UserCode.new(s_value: " @$; "),
              nullable: true,
              precedence_sym: nil,
              lineno: 18,
            ),
            Rule.new(
              id: 4,
              lhs: grammar.find_symbol_by_s_value!("emp"),
              rhs: [
              ],
              token_code: T::UserCode.new(s_value: " @0; "),
              nullable: true,
              precedence_sym: nil,
              lineno: 20,
            ),
          ])
        end

        context "includes named references" do
          it "can parse" do
            y = <<~INPUT
              %{
              // Prologue
              %}
              
              %union {
                int i;
              }
              
              %token NUM
              %type <val> expr
              
              %%
              
              input       : /* empty */
                          | input line
              ;
              
              line        : '\\n'
                          | expr '\\n'
                              { printf("\\t%.10g\\n", $expr); }
              ;
              
              expr[result]: NUM
                          | expr[left] expr[right] '+'
                              { $result = $left + $right; }
                          | expr expr '-'
                              { $$ = $1 - $2; }
              ;
            INPUT
            grammar = Lrama::Parser.new(y, "parse.y").parse
            grammar.prepare
            grammar.validate!

            expect(grammar.rules).to eq([
              Rule.new(
                id: 0,
                lhs: grammar.find_symbol_by_s_value!("$accept"),
                rhs: [
                  grammar.find_symbol_by_s_value!("input"),
                  grammar.find_symbol_by_s_value!("YYEOF"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("YYEOF"),
                lineno: 14,
              ),
              Rule.new(
                id: 1,
                lhs: grammar.find_symbol_by_s_value!("input"),
                rhs: [
                ],
                token_code: nil,
                nullable: true,
                precedence_sym: nil,
                lineno: 14,
              ),
              Rule.new(
                id: 2,
                lhs: grammar.find_symbol_by_s_value!("input"),
                rhs: [
                  grammar.find_symbol_by_s_value!("input"),
                  grammar.find_symbol_by_s_value!("line"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: nil,
                lineno: 15,
              ),
              Rule.new(
                id: 3,
                lhs: grammar.find_symbol_by_s_value!("line"),
                rhs: [
                  grammar.find_symbol_by_s_value!("'\\n'"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("'\\n'"),
                lineno: 18,
              ),
              Rule.new(
                id: 4,
                lhs: grammar.find_symbol_by_s_value!("line"),
                rhs: [
                  grammar.find_symbol_by_s_value!("expr"),
                  grammar.find_symbol_by_s_value!("'\\n'"),
                ],
                token_code: T::UserCode.new(s_value: " printf(\"\\t%.10g\\n\", $expr); "),
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("'\\n'"),
                lineno: 19,
              ),
              Rule.new(
                id: 5,
                lhs: grammar.find_symbol_by_s_value!("expr"),
                rhs: [
                  grammar.find_symbol_by_s_value!("NUM"),
                ],
                token_code: nil,
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("NUM"),
                lineno: 23,
              ),
              Rule.new(
                id: 6,
                lhs: grammar.find_symbol_by_s_value!("expr"),
                rhs: [
                  grammar.find_symbol_by_s_value!("expr"),
                  grammar.find_symbol_by_s_value!("expr"),
                  grammar.find_symbol_by_s_value!("'+'"),
                ],
                token_code: T::UserCode.new(s_value: " $result = $left + $right; "),
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("'+'"),
                lineno: 24,
              ),
              Rule.new(
                id: 7,
                lhs: grammar.find_symbol_by_s_value!("expr"),
                rhs: [
                  grammar.find_symbol_by_s_value!("expr"),
                  grammar.find_symbol_by_s_value!("expr"),
                  grammar.find_symbol_by_s_value!("'-'"),
                ],
                token_code: T::UserCode.new(s_value: " $$ = $1 - $2; "),
                nullable: false,
                precedence_sym: grammar.find_symbol_by_s_value!("'-'"),
                lineno: 26,
              ),
            ])
          end
        end

        it "can parse a rule when a block comment appears before the colon" do
          y = <<~INPUT
            %%

            program:
                stmt
            ;

            stmt
                /* some block comment */
                : %empty
            ;
          INPUT

          parser = Lrama::Parser.new(y, "parse.y")

          expect { parser.parse }.not_to raise_error
        end

        context "includes invalid named references" do
          it "raise an error" do
            y = <<~INPUT
              %{
              // Prologue
              %}
              
              %union {
                int i;
              }
              
              %token NUM
              %type <val> expr
              
              %%
              
              input       : /* empty */
                          | input line
              ;
              
              line        : '\\n'
                          | expr '\\n'
                              { printf("\\t%.10g\\n", $expr); }
              ;
              
              expr[result]: NUM
                          | expr[left] expr[right] '+'
                              {
                                // comment
                                $results = $left + $right;
                                // comment
                              }
                          | expr expr '-'
                              { $$ = $1 - $2; }
              ;
            INPUT

            expected = <<~ERROR
              parse.y:27:18: Referring symbol `results` is not found.
                27 |                   $results = $left + $right;
                   |                   ^~~~~~~~
            ERROR

            expect do
              grammar = Lrama::Parser.new(y, "parse.y").parse
              grammar.prepare
              grammar.validate!
            end.to raise_error(expected)
          end
        end
      end
    end

    describe "error messages" do
      context "when the grammar has no rules" do
        {
          "only token declarations" => "%%\n%token NUMBER;\n",
          "an explicit start symbol" => "%start start\n%%\n%token NUMBER;\n",
          "only parameterized rules" => "%%\n%rule wrap(X): X;\n",
          "only inline rules" => "%%\n%rule %inline op: '+';\n",
        }.each do |description, y|
          it "rejects #{description}" do
            grammar = Lrama::Parser.new(y, "parse.y").parse

            expect { grammar.prepare }.to raise_error(RuntimeError, "no rules in the input grammar")
          end
        end
      end

      it "locates invalid references after multibyte text on multiple lines" do
        y = <<~'GRAMMAR'
          %%
          expr: 'a' {
            /* 日本 */
            puts("é🙂"); $missing;
          };
        GRAMMAR

        expect do
          grammar = Lrama::Parser.new(y, "parse.y").parse
          grammar.prepare
        end.to raise_error(<<~ERROR)
          parse.y:4:14: Referring symbol `missing` is not found.
             4 |   puts("é🙂"); $missing;
               |               ^~~~~~~~
        ERROR
      end

      context "when the start symbol is not defined" do
        it "reports the symbol and its location" do
          y = <<~INPUT
            %start nosuch
            %%
            program: "a" ;
          INPUT

          expect do
            grammar = Lrama::Parser.new(y, "parse.y").parse
            grammar.prepare
          end.to raise_error(<<~ERROR)
            parse.y:1:7: symbol nosuch is used, but is not defined as a token and has no rules
               1 | %start nosuch
                 |        ^~~~~~
          ERROR
        end
      end

      context "error_value has line number and column" do
        it "contains line number and column" do
          y = <<~INPUT
            %{
            // Prologue
            %}
            
            %expect invalid
            
            %%
            
            program: /* empty */
                   ;
          INPUT

          parser = Lrama::Parser.new(y, "error_messages/parse.y")

          expect { parser.parse }.to raise_error(ParseError, <<~ERROR)
            error_messages/parse.y:5:8: parse error on value 'invalid' (IDENTIFIER)
               5 | %expect invalid
                 |         ^~~~~~~
          ERROR
        end
      end

      context "error_value doesn't have line number and column" do
        it "contains line number and column" do
          y = <<~INPUT
            %{
            // Prologue
            %}
            
            %expect 0 10
            
            %%
            
            program: /* empty */
                   ;
          INPUT

          parser = Lrama::Parser.new(y, "error_messages/parse.y")

          expect { parser.parse }.to raise_error(ParseError, <<~ERROR)
            error_messages/parse.y:5:10: parse error on value 10 (INTEGER)
               5 | %expect 0 10
                 |           ^~
          ERROR
        end
      end

      context "line of invalid syntax contains tab" do
        it "correctly mark the location of an error" do
          y = <<~INPUT
            %{
            // Prologue
            %}
            
            %expect\t\tinvalid
            
            %%
            
            program: /* empty */
                   ;
          INPUT

          parser = Lrama::Parser.new(y, "error_messages/parse.y")

          expect { parser.parse }.to raise_error(ParseError, <<~ERROR)
            error_messages/parse.y:5:9: parse error on value 'invalid' (IDENTIFIER)
               5 | %expect\t\tinvalid
                 |        \t\t^~~~~~~
          ERROR
        end
      end

      context "when pass the terminal symbol to `%nterm`" do
        it "rejects a token declared after %nterm" do
          y = "%nterm NUM\n%token NUM\n%%\nstart: NUM;\n"

          expect { Lrama::Parser.new(y, "nterm.y").parse }
            .to raise_error(ParseError, /symbol NUM redeclared as a nonterminal/)
        end

        it "raises an error" do
          y = <<~INPUT
            %{
            // Prologue
            %}
            
            %token EOI 0 "EOI"
            %nterm EOI
            
            %%
            
            program: /* empty */
                   ;
          INPUT

          parser = Lrama::Parser.new(y, "error_messages/parse.y")

          expect { parser.parse }.to raise_error(ParseError, <<~ERROR)
            error_messages/parse.y:6:7: symbol EOI redeclared as a nonterminal
               6 | %nterm EOI
                 |        ^~~
          ERROR
        end
      end

      context "when multiple %empty" do
        it "raises an error" do
          y = <<~INPUT
            %{
            // Prologue
            %}
            
            %%
            
            program: %empty %empty
                   ;
          INPUT

          parser = Lrama::Parser.new(y, "error_messages/parse.y")

          expect { parser.parse }.to raise_error(ParseError, <<~'ERROR')
            error_messages/parse.y:7:9: %empty on non-empty rule
               7 | program: %empty %empty
                 |          ^~~~~~
          ERROR
        end
      end

      context "when symbol after %empty" do
        it "raises an error" do
          y = <<~INPUT
            %{
            // Prologue
            %}

            %token NUMBER
            
            %%
            
            program: NUMBER %empty
                   ;
          INPUT

          parser = Lrama::Parser.new(y, "error_messages/parse.y")

          expect { parser.parse }.to raise_error(ParseError, <<~'ERROR')
            error_messages/parse.y:9:16: %empty on non-empty rule
               9 | program: NUMBER %empty
                 |                 ^~~~~~
          ERROR
        end
      end

      context "when %empty is misused in a later alternative" do
        [
          ["A | B %empty", 13],
          ["A | %empty B", 11],
          ["A | %empty %empty", 11],
          ["A | A | B %empty", 17],
        ].each do |rhs, column|
          it "rejects #{rhs}" do
            y = <<~INPUT
              %token A B
              %%
              start: #{rhs};
            INPUT

            parser = Lrama::Parser.new(y, "error_messages/parse.y")

            expect { parser.parse }.to raise_error(ParseError, <<~ERROR)
              error_messages/parse.y:3:#{column}: %empty on non-empty rule
                 3 | start: #{rhs};
                   | #{' ' * column}^~~~~~
            ERROR
          end
        end
      end
    end
  end

  describe "#fill_symbol_number" do
    {
      "%token A 259\n%token B C" => [256, 260, 259, 261, 262],
      "%token B C\n%token A 259" => [256, 260, 259, 261, 262],
      "%token A 256\n%token B C" => [257, 258, 256, 259, 260],
      "%token A 257\n%token B C" => [256, 258, 257, 259, 260],
      "%token A 300\n%token B C" => [256, 301, 300, 302, 303],
      "%token A 255\n%token B C" => [256, 257, 255, 258, 259],
      "%token error 300\n%token A B C" => [300, 301, 302, 303, 304],
      "%token YYUNDEF 300\n%token A B C" => [256, 300, 301, 302, 303],
    }.each do |declarations, expected_ids|
      it "assigns unused token codes like Bison for #{declarations.inspect}" do
        grammar = Lrama::Parser.new("#{declarations}\n%%\nstart: A B C 'a';\n", "token_numbers.y").parse
        grammar.prepare
        grammar.validate!
        token_ids = grammar.terms.map { |term| [term.name, term.token_id] }.to_h

        expect(token_ids.values_at("YYerror", "YYUNDEF", "A", "B", "C")).to eq(expected_ids)
        expect(token_ids["'a'"]).to eq(97)
        expect(token_ids.values.uniq.size).to eq(token_ids.size)
      end
    end

    it "fills token_id of Token::Char" do
      y = <<~INPUT
        %{
        // Prologue
        %}
        
        %union {
          int i;
        }
        
        %token '\\b' "BS"
        %token '\\f' "FF"
        %token '\\n' "LF"
        %token '\\r' "CR"
        %token '\\t' "HT"
        %token '\\v' "VT"
        
        %token <i> keyword_class
        %token <i> tSTRING
        %token <i> keyword_end
        
        %%
        
        program: class ;
        
        class : keyword_class tSTRING keyword_end ;
        
        %%
      INPUT
      grammar = Lrama::Parser.new(y, "parse.y").parse
      grammar.prepare
      grammar.validate!
      terms = grammar.terms.sort_by(&:number).map do |term|
        [term.id.name, term.token_id]
      end

      expect(terms).to eq([
        ["YYEOF", 0],
        ["YYerror", 256],
        ["YYUNDEF", 257],
        ["'\\b'", 8],
        ["'\\f'", 12],
        ["'\\n'", 10],
        ["'\\r'", 13],
        ["'\\t'", 9],
        ["'\\v'", 11],
        ["keyword_class", 258],
        ["tSTRING", 259],
        ["keyword_end", 260],
      ])
    end
  end

  describe "#normalize_rules" do
    describe "referring_symbol" do
      it "uses a tag specified in code" do
        y = <<~INPUT
          %{
          // Prologue
          %}
          
          %union {
            int i;
            long l;
          }
          
          %token <i> keyword_class
          %token <i> tSTRING
          %token <i> keyword_end
          
          %%
          
          program: class ;
          
          class : keyword_class tSTRING keyword_end
                  { $<l>$; }
                ;
          
          %%
        INPUT
        grammar = Lrama::Parser.new(y, "parse.y").parse
        grammar.prepare
        grammar.validate!
        codes = grammar.rules.map(&:token_code)

        expect(codes.count).to eq(3)
        expect(codes[0]).to be nil
        expect(codes[1]).to be nil
        expect(codes[2].references.count).to eq(1)
        expect(codes[2].references[0].ex_tag.s_value).to eq("<l>")
      end
    end
  end

  describe "PSLR directives" do
    it "evaluates lexical declarations on both sides of %% in source order" do
      grammar = Lrama::Parser.new(<<~GRAMMAR, "declarations.y").parse
        %token <first> A 300 "letter"
        %token-pattern <one> A /a/ <two> B /b/
        %%
        start: "letter" B;
        %token-action A { a(); } B { b(); };
        %token-pattern <last> C /c/;
      GRAMMAR

      grammar.prepare
      expect(grammar.token_patterns.map { |pattern| [pattern.name, pattern.tag.s_value] }).to eq([
        ["A", "<one>"], ["B", "<two>"], ["C", "<last>"]
      ])
      expect(grammar.find_symbol_by_s_value!("A").token_id).to eq(300)
      expect(grammar.token_actions.map(&:token_name)).to eq(%w[A B])
      expect(grammar.nodes.map { |node| node.loc.first_line }).to eq([1, 2, 2, 4, 5, 5, 6])
    end

    describe "%token-pattern" do
      it "resumes lexing line comments after a declaration in the rules section" do
        grammar = Lrama::Parser.new(<<~GRAMMAR, "declarations.y").parse
          %%
          %token-pattern A /a/;
          start: A // first rule
          ;
        GRAMMAR
        grammar.prepare
        expect(grammar.rules.last.rhs.map(&:name)).to eq(["A"])
      end

      it "parses a single token pattern" do
        y = <<~GRAMMAR
          %token-pattern RSHIFT />>/ "right shift"
          %%
          program: RSHIFT
        GRAMMAR

        grammar = Lrama::Parser.new(y, "pslr_test.y").parse
        grammar.prepare
        grammar.validate!

        expect(grammar.token_patterns.size).to eq(1)
        token_pattern = grammar.token_patterns.first
        expect(token_pattern.name).to eq("RSHIFT")
        expect(token_pattern.regex_pattern).to eq(">>")
        expect(token_pattern.alias_name).to eq("\"right shift\"")
      end

      it "parses multiple token patterns" do
        y = <<~GRAMMAR
          %token-pattern RSHIFT />>/ "right shift"
          %token-pattern RANGLE />/ "right angle"
          %token-pattern LANGLE /</ "left angle"
          %token-pattern ID /[a-zA-Z_][a-zA-Z0-9_]*/
          %%
          program: RSHIFT | RANGLE | LANGLE | ID
        GRAMMAR

        grammar = Lrama::Parser.new(y, "pslr_test.y").parse
        grammar.prepare
        grammar.validate!

        expect(grammar.token_patterns.size).to eq(4)
        names = grammar.token_patterns.map(&:name)
        expect(names).to eq(["RSHIFT", "RANGLE", "LANGLE", "ID"])
      end

      it "parses token patterns with tags" do
        y = <<~GRAMMAR
          %token-pattern <str> RSHIFT />>/ "right shift"
          %%
          program: RSHIFT
        GRAMMAR

        grammar = Lrama::Parser.new(y, "pslr_test.y").parse
        grammar.prepare
        grammar.validate!

        expect(grammar.token_patterns.size).to eq(1)
        token_pattern = grammar.token_patterns.first
        expect(token_pattern.tag.s_value).to eq("<str>")
      end

      [
        "%token A",
        "%left A",
        "%lex-prec A -~ A",
        "%lex-tie A B",
        "%lex-no-tie A B",
        "%symbol-set letters A",
        '%token <old> A 300 "old letter"'
      ].each do |declaration|
        it "applies token pattern tags and aliases after #{declaration}" do
          y = <<~GRAMMAR
            %union { int val; int old; }
            #{declaration}
            %token-pattern <val> A /a/ "letter"
            %%
            start: "letter" { use($1); } ;
          GRAMMAR
          grammar = Lrama::Parser.new(y, "token_pattern_attributes.y").parse
          grammar.prepare
          grammar.validate!

          rule = grammar.rules.last
          expect(rule.translated_code(grammar)).to eq(" use((yyvsp[0].val)); ")
          expect(rule.rhs.first.name).to eq("A")
          expect(rule.rhs.first.alias_name).to eq('"letter"')
        end
      end

      it "preserves token attributes omitted by a token pattern declaration" do
        y = <<~GRAMMAR
          %union { int val; }
          %token <val> A 300 "letter"
          %token-pattern A /a/
          %%
          start: "letter" { use($1); } ;
        GRAMMAR
        grammar = Lrama::Parser.new(y, "token_pattern_attributes.y").parse
        grammar.prepare
        grammar.validate!

        rule = grammar.rules.last
        expect(rule.translated_code(grammar)).to eq(" use((yyvsp[0].val)); ")
        expect(rule.rhs.first.name).to eq("A")
        expect(rule.rhs.first.alias_name).to eq('"letter"')
        expect(rule.rhs.first.token_id).to eq(300)
      end

      it "parses escaped slashes inside token patterns" do
        y = <<~GRAMMAR
          %token-pattern SLASH /\\//
          %%
          program: SLASH
        GRAMMAR

        grammar = Lrama::Parser.new(y, "pslr_test.y").parse
        grammar.prepare
        grammar.validate!

        expect(grammar.token_patterns.first.regex_pattern).to eq("\\/")
      end

      it "keeps empty token patterns available for scanner diagnostics" do
        y = <<~GRAMMAR
          %token-pattern EMPTY //
          %%
          program: EMPTY
        GRAMMAR

        grammar = Lrama::Parser.new(y, "pslr_test.y").parse
        grammar.prepare
        grammar.validate!

        expect(grammar.token_patterns.first.regex_pattern).to eq("")
      end
    end

    describe "%lex-prec" do
      it "parses shorter priority rule" do
        y = <<~GRAMMAR
          %token RANGLE RSHIFT
          %lex-prec RANGLE -s RSHIFT
          %%
          program: RANGLE | RSHIFT
        GRAMMAR

        grammar = Lrama::Parser.new(y, "pslr_test.y").parse
        grammar.prepare
        grammar.validate!

        expect(grammar.lex_prec.declarations.size).to eq(1)
        grammar.finalize_lexical_declarations!
        expect(grammar.lex_prec.shortest_pair?("RANGLE", "RSHIFT")).to be true
      end

      it "parses identity-right longest rule" do
        y = <<~GRAMMAR
          %token IF ID
          %lex-prec ID <~ IF
          %%
          program: IF | ID
        GRAMMAR

        grammar = Lrama::Parser.new(y, "pslr_test.y").parse
        grammar.prepare
        grammar.validate!

        expect(grammar.lex_prec.declarations.size).to eq(1)
        grammar.finalize_lexical_declarations!
        expect(grammar.lex_prec.identity_precedes?("IF", "ID")).to be true
        expect(grammar.lex_prec.longest_pair?("ID", "IF")).to be true
      end

      it "parses chained lex-prec rules" do
        y = <<~GRAMMAR
          %token IF ELSE WHILE ID
          %lex-prec ID <- WHILE <- ELSE <- IF
          %%
          program: IF | ELSE | WHILE | ID
        GRAMMAR

        grammar = Lrama::Parser.new(y, "pslr_test.y").parse
        grammar.prepare
        grammar.validate!

        expect(grammar.lex_prec.declarations.size).to eq(3)
        grammar.finalize_lexical_declarations!
        expect(grammar.lex_prec.identity_precedes?("WHILE", "ID")).to be true
        expect(grammar.lex_prec.identity_precedes?("ELSE", "WHILE")).to be true
        expect(grammar.lex_prec.identity_precedes?("IF", "ELSE")).to be true
        expect(grammar.lex_prec.identity_precedes?("IF", "ID")).to be false
      end

      it "parses symbol sets and lexical ties" do
        y = <<~GRAMMAR
          %token IF WHILE ID RANGLE RSHIFT
          %symbol-set keywords IF WHILE
          %lex-tie ID keywords
          %lex-no-tie RANGLE RSHIFT
          %%
          program: IF | WHILE | ID | RANGLE | RSHIFT
        GRAMMAR

        grammar = Lrama::Parser.new(y, "pslr_test.y").parse
        grammar.prepare
        grammar.validate!

        expect(grammar.symbol_sets.fetch("keywords").map(&:s_value)).to eq(["IF", "WHILE"])
        expect(grammar.lex_tie.declarations.map(&:kind)).to eq([:tie, :no_tie])
        expect(grammar.lex_tie.no_tie?("RANGLE", "RSHIFT")).to be true
      end
    end

    describe "%define lr.type pslr" do
      it "recognizes pslr lr.type" do
        y = <<~GRAMMAR
          %define lr.type pslr
          %token ID
          %%
          program: ID
        GRAMMAR

        grammar = Lrama::Parser.new(y, "pslr_test.y").parse
        grammar.prepare
        grammar.validate!

        expect(grammar.pslr_defined?).to be true
      end
    end

    describe "%token-action" do
      it "parses a single token action" do
        y = <<~GRAMMAR
          %token ID
          %token-action ID { printf("matched ID"); }
          %%
          program: ID
        GRAMMAR

        grammar = Lrama::Parser.new(y, "pslr_test.y").parse
        grammar.prepare
        grammar.validate!

        expect(grammar.token_actions.size).to eq(1)
        action = grammar.token_actions.first
        expect(action.token_name).to eq("ID")
        expect(action.code.s_value).to include("printf")
      end

      it "parses multiple token actions" do
        y = <<~GRAMMAR
          %token ID NUM
          %token-action ID { handle_id(); } NUM { handle_num(); }
          %%
          program: ID | NUM
        GRAMMAR

        grammar = Lrama::Parser.new(y, "pslr_test.y").parse
        grammar.prepare
        grammar.validate!

        expect(grammar.token_actions.size).to eq(2)
        expect(grammar.token_actions.map(&:token_name)).to eq(["ID", "NUM"])
      end
    end

  end
end
