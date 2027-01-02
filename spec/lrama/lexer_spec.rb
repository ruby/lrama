# frozen_string_literal: true

require "timeout"

RSpec.describe Lrama::Lexer do
  let(:token_class) { Lrama::Lexer::Token }

  describe '#next_token' do
    context 'identifier lookahead' do
      it 'does not materialize the remaining input' do
        grammar_file = Lrama::Lexer::GrammarFile.new("large.y", "rule: TOKEN;\n" * 1_000)
        lexer = Lrama::Lexer.new(grammar_file)

        expect(lexer.instance_variable_get(:@scanner)).not_to receive(:rest)
        expect(lexer.next_token).to eq([:IDENT_COLON, token_class::Ident.new(s_value: 'rule')])
      end

      it 'preserves token positions across comments and named references' do
        grammar_file = Lrama::Lexer::GrammarFile.new("lookahead.y", <<~INPUT)
          prefix
          stmt /* 日本 */ [lhs]
           // between
           : VALUE[ref] next
        INPUT
        lexer = Lrama::Lexer.new(grammar_file)
        tokens = []
        while (token = lexer.next_token)
          value = token[1]
          tokens << [token[0], value.s_value, value.first_line, value.first_column, value.last_line, value.last_column]
        end

        expect(tokens).to eq([
          [:IDENTIFIER, 'prefix', 1, 0, 1, 6],
          [:IDENT_COLON, 'stmt', 2, 0, 2, 4],
          ['[', '[', 2, 14, 2, 15],
          [:IDENTIFIER, 'lhs', 2, 15, 2, 18],
          [']', ']', 2, 18, 2, 19],
          [':', ':', 4, 1, 4, 2],
          [:IDENTIFIER, 'VALUE', 4, 3, 4, 8],
          ['[', '[', 4, 8, 4, 9],
          [:IDENTIFIER, 'ref', 4, 9, 4, 12],
          [']', ']', 4, 12, 4, 13],
          [:IDENTIFIER, 'next', 4, 14, 4, 18],
        ])
      end

      it 'leaves incomplete named references for subsequent tokens' do
        ['stmt [', 'stmt []:', 'stmt [lhs :', 'stmt [lhs] value'].each do |text|
          lexer = Lrama::Lexer.new(Lrama::Lexer::GrammarFile.new("lookahead.y", text))

          expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'stmt')])
          expect(lexer.next_token).to eq(['[', token_class::Token.new(s_value: '[')])
        end
      end
    end

    context 'directives' do
      %w(%tokens %token_extra %token.A %token-extra %expect0 %after-shift-error-tokens).each do |directive|
        it "rejects #{directive} instead of matching a directive prefix" do
          grammar_file = Lrama::Lexer::GrammarFile.new("directive.y", "#{directive} A")
          lexer = Lrama::Lexer.new(grammar_file)

          expect { lexer.next_token }.to raise_error(ParseError, /directive\.y:1:0: Unexpected token/)
        end
      end

      it 'recognizes every complete directive name at end of input' do
        described_class::PERCENT_TOKENS.each do |directive|
          grammar_file = Lrama::Lexer::GrammarFile.new("directive.y", directive)
          lexer = Lrama::Lexer.new(grammar_file)

          expect(lexer.next_token).to eq([directive, token_class::Token.new(s_value: directive)])
          expect(lexer.next_token).to be_nil
        end
      end

      it 'recognizes directives before whitespace, punctuation, and comments' do
        {
          "%token A" => "%token",
          "%token\nA" => "%token",
          "%token<tag>A" => "%token",
          "%left'+'" => "%left",
          "%code{}" => "%code",
          "%token/* comment */A" => "%token",
          "%token// comment\nA" => "%token",
        }.each do |text, directive|
          grammar_file = Lrama::Lexer::GrammarFile.new("directive.y", text)
          lexer = Lrama::Lexer.new(grammar_file)

          expect(lexer.next_token).to eq([directive, token_class::Token.new(s_value: directive)])
        end
      end
    end

    context 'basic.y' do
      it do
        path = fixture_path("common/basic.y")
        text = File.read(path)
        grammar_file = Lrama::Lexer::GrammarFile.new(path, text)
        lexer = Lrama::Lexer.new(grammar_file)

        expect(lexer.next_token).to eq(['%require', token_class::Token.new(s_value: '%require')])
        expect(lexer.next_token).to eq([:STRING, token_class::Str.new(s_value: '"3.0"')])
        expect(lexer.next_token).to eq(['%{', token_class::Token.new(s_value: '%{')])

        lexer.status = :c_declaration
        lexer.end_symbol = '%}'
        token = lexer.next_token
        expect(token).to eq([:C_DECLARATION, token_class::UserCode.new(s_value: "\n// Prologue\n")])
        expect(token[1].location).to eq Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 7, first_column: 2, last_line: 9, last_column: 0)
        lexer.status = :initial

        expect(lexer.next_token).to eq(['%}', token_class::Token.new(s_value: '%}')])
        expect(lexer.next_token).to eq(['%expect', token_class::Token.new(s_value: '%expect')])
        expect(lexer.next_token).to eq([:INTEGER, token_class::Int.new(s_value: 0)])
        expect(lexer.next_token).to eq(['%define', token_class::Token.new(s_value: '%define')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'api.pure')])
        expect(lexer.next_token).to eq(['%define', token_class::Token.new(s_value: '%define')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'parse.error')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'verbose')])
        expect(lexer.next_token).to eq(['%define', token_class::Token.new(s_value: '%define')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'api.prefix')])
        expect(lexer.next_token).to eq(['{', token_class::Token.new(s_value: '{')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'prefix')])
        expect(lexer.next_token).to eq(['}', token_class::Token.new(s_value: '}')])
        expect(lexer.next_token).to eq(['%printer', token_class::Token.new(s_value: '%printer')])
        expect(lexer.next_token).to eq(['{', token_class::Token.new(s_value: '{')])

        lexer.status = :c_declaration
        lexer.end_symbol = '}'
        token = lexer.next_token
        expect(token).to eq([:C_DECLARATION, token_class::UserCode.new(s_value: "\n    print_int();\n")])
        expect(token[1].location).to eq Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 16, first_column: 10, last_line: 18, last_column: 0)
        lexer.status = :initial

        expect(lexer.next_token).to eq(['}', token_class::Token.new(s_value: '}')])
        expect(lexer.next_token).to eq([:TAG, token_class::Tag.new(s_value: '<int>')])
        expect(lexer.next_token).to eq(['%printer', token_class::Token.new(s_value: '%printer')])
        expect(lexer.next_token).to eq(['{', token_class::Token.new(s_value: '{')])

        lexer.status = :c_declaration
        lexer.end_symbol = '}'
        token = lexer.next_token
        expect(token).to eq([:C_DECLARATION, token_class::UserCode.new(s_value: "\n    print_token();\n")])
        expect(token[1].location).to eq Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 19, first_column: 10, last_line: 21, last_column: 0)
        lexer.status = :initial

        expect(lexer.next_token).to eq(['}', token_class::Token.new(s_value: '}')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'tNUMBER')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'tSTRING')])
        expect(lexer.next_token).to eq(['%lex-param', token_class::Token.new(s_value: '%lex-param')])
        expect(lexer.next_token).to eq(['{', token_class::Token.new(s_value: '{')])

        lexer.status = :c_declaration
        lexer.end_symbol = '}'
        token = lexer.next_token
        expect(token).to eq([:C_DECLARATION, token_class::UserCode.new(s_value: 'struct lex_params *p')])
        expect(token[1].location).to eq Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 23, first_column: 12, last_line: 23, last_column: 32)
        lexer.status = :initial

        expect(lexer.next_token).to eq(['}', token_class::Token.new(s_value: '}')])
        expect(lexer.next_token).to eq(['%parse-param', token_class::Token.new(s_value: '%parse-param')])
        expect(lexer.next_token).to eq(['{', token_class::Token.new(s_value: '{')])

        lexer.status = :c_declaration
        lexer.end_symbol = '}'
        token = lexer.next_token
        expect(token).to eq([:C_DECLARATION, token_class::UserCode.new(s_value: 'struct parse_params *p')])
        expect(token[1].location).to eq Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 24, first_column: 14, last_line: 24, last_column: 36)
        lexer.status = :initial

        expect(lexer.next_token).to eq(['}', token_class::Token.new(s_value: '}')])
        expect(lexer.next_token).to eq(['%initial-action', token_class::Token.new(s_value: '%initial-action')])
        expect(lexer.next_token).to eq(['{', token_class::Token.new(s_value: '{')])

        lexer.status = :c_declaration
        lexer.end_symbol = '}'
        token = lexer.next_token
        expect(token).to eq([:C_DECLARATION, token_class::UserCode.new(s_value: "\n    initial_action_func(@$);\n")])
        expect(token[1].location).to eq Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 27, first_column: 1, last_line: 29, last_column: 0)
        lexer.status = :initial

        expect(lexer.next_token).to eq(['}', token_class::Token.new(s_value: '}')])
        expect(lexer.next_token).to eq([';', token_class::Token.new(s_value: ';')])
        expect(lexer.next_token).to eq([';', token_class::Token.new(s_value: ';')])
        expect(lexer.next_token).to eq(['%union', token_class::Token.new(s_value: '%union')])
        expect(lexer.next_token).to eq(['{', token_class::Token.new(s_value: '{')])

        lexer.status = :c_declaration
        lexer.end_symbol = '}'
        token = lexer.next_token
        expect(token).to eq([:C_DECLARATION, token_class::UserCode.new(s_value: "\n    int i;\n    long l;\n    char *str;\n")])
        expect(token[1].location).to eq Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 31, first_column: 8, last_line: 35, last_column: 0)
        lexer.status = :initial

        expect(lexer.next_token).to eq(['}', token_class::Token.new(s_value: '}')])
        expect(lexer.next_token).to eq(['%token', token_class::Token.new(s_value: '%token')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'EOI')])
        expect(lexer.next_token).to eq([:INTEGER, token_class::Int.new(s_value: 0)])
        expect(lexer.next_token).to eq([:STRING, token_class::Str.new(s_value: '"EOI"')])
        expect(lexer.next_token).to eq(['%token', token_class::Token.new(s_value: '%token')])
        expect(lexer.next_token).to eq([:TAG, token_class::Tag.new(s_value: '<i>')])
        expect(lexer.next_token).to eq([:CHARACTER, token_class::Char.new(s_value: "'\\\\'")])
        expect(lexer.next_token).to eq([:STRING, token_class::Str.new(s_value: '"backslash"')])
        expect(lexer.next_token).to eq(['%token', token_class::Token.new(s_value: '%token')])
        expect(lexer.next_token).to eq([:TAG, token_class::Tag.new(s_value: '<i>')])
        expect(lexer.next_token).to eq([:CHARACTER, token_class::Char.new(s_value: "'\\13'")])
        expect(lexer.next_token).to eq([:STRING, token_class::Str.new(s_value: '"escaped vertical tab"')])
        expect(lexer.next_token).to eq(['%token', token_class::Token.new(s_value: '%token')])
        expect(lexer.next_token).to eq([:TAG, token_class::Tag.new(s_value: '<i>')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'keyword_class')])
        expect(lexer.next_token).to eq(['%token', token_class::Token.new(s_value: '%token')])
        expect(lexer.next_token).to eq([:TAG, token_class::Tag.new(s_value: '<i>')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'keyword_class2')])
        expect(lexer.next_token).to eq(['%token', token_class::Token.new(s_value: '%token')])
        expect(lexer.next_token).to eq([:TAG, token_class::Tag.new(s_value: '<l>')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'tNUMBER')])
        expect(lexer.next_token).to eq(['%token', token_class::Token.new(s_value: '%token')])
        expect(lexer.next_token).to eq([:TAG, token_class::Tag.new(s_value: '<str>')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'tSTRING')])
        expect(lexer.next_token).to eq(['%token', token_class::Token.new(s_value: '%token')])
        expect(lexer.next_token).to eq([:TAG, token_class::Tag.new(s_value: '<i>')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'keyword_end')])
        expect(lexer.next_token).to eq([:STRING, token_class::Str.new(s_value: '"end"')])
        expect(lexer.next_token).to eq(['%token', token_class::Token.new(s_value: '%token')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'tPLUS')])
        expect(lexer.next_token).to eq([:STRING, token_class::Str.new(s_value: '"+"')])
        expect(lexer.next_token).to eq(['%token', token_class::Token.new(s_value: '%token')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'tMINUS')])
        expect(lexer.next_token).to eq([:STRING, token_class::Str.new(s_value: '"-"')])
        expect(lexer.next_token).to eq(['%token', token_class::Token.new(s_value: '%token')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'tEQ')])
        expect(lexer.next_token).to eq([:STRING, token_class::Str.new(s_value: '"="')])
        expect(lexer.next_token).to eq(['%token', token_class::Token.new(s_value: '%token')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'tEQEQ')])
        expect(lexer.next_token).to eq([:STRING, token_class::Str.new(s_value: '"=="')])
        expect(lexer.next_token).to eq(['%type', token_class::Token.new(s_value: '%type')])
        expect(lexer.next_token).to eq([:TAG, token_class::Tag.new(s_value: '<i>')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'class')])
        expect(lexer.next_token).to eq(['%nonassoc', token_class::Token.new(s_value: '%nonassoc')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'tEQEQ')])
        expect(lexer.next_token).to eq(['%left', token_class::Token.new(s_value: '%left')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'tPLUS')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'tMINUS')])
        expect(lexer.next_token).to eq([:CHARACTER, token_class::Char.new(s_value: "'>'")])
        expect(lexer.next_token).to eq(['%right', token_class::Token.new(s_value: '%right')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'tEQ')])
        expect(lexer.next_token).to eq(['%%', token_class::Token.new(s_value: '%%')])
        expect(lexer.next_token).to eq([:IDENT_COLON, token_class::Ident.new(s_value: 'program')])
        expect(lexer.next_token).to eq([':', token_class::Token.new(s_value: ':')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'class')])
        expect(lexer.next_token).to eq(['|', token_class::Token.new(s_value: '|')])
        expect(lexer.next_token).to eq([:CHARACTER, token_class::Char.new(s_value: "'+'")])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'strings_1')])
        expect(lexer.next_token).to eq(['|', token_class::Token.new(s_value: '|')])
        expect(lexer.next_token).to eq([:CHARACTER, token_class::Char.new(s_value: "'-'")])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'strings_2')])
        expect(lexer.next_token).to eq([';', token_class::Token.new(s_value: ';')])
        expect(lexer.next_token).to eq([:IDENT_COLON, token_class::Ident.new(s_value: 'class')])
        expect(lexer.next_token).to eq([':', token_class::Token.new(s_value: ':')])
        expect(lexer.next_token).to eq(['%prec', token_class::Token.new(s_value: '%prec')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'tPLUS')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'keyword_class')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'tSTRING')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'keyword_end')])
        expect(lexer.next_token).to eq(['{', token_class::Token.new(s_value: '{')])

        lexer.status = :c_declaration
        lexer.end_symbol = '}'
        token = lexer.next_token
        expect(token).to eq([:C_DECLARATION, token_class::UserCode.new(s_value: " code 1 ")])
        expect(token[1].location).to eq Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 64, first_column: 11, last_line: 64, last_column: 19)
        lexer.status = :initial

        expect(lexer.next_token).to eq(['}', token_class::Token.new(s_value: '}')])
        expect(lexer.next_token).to eq(['|', token_class::Token.new(s_value: '|')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'keyword_class')])
        expect(lexer.next_token).to eq(['{', token_class::Token.new(s_value: '{')])

        lexer.status = :c_declaration
        lexer.end_symbol = '}'
        token = lexer.next_token
        expect(token).to eq([:C_DECLARATION, token_class::UserCode.new(s_value: " code 2 ")])
        expect(token[1].location).to eq Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 65, first_column: 23, last_line: 65, last_column: 31)
        lexer.status = :initial

        expect(lexer.next_token).to eq(['}', token_class::Token.new(s_value: '}')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'tSTRING')])
        expect(lexer.next_token).to eq([:CHARACTER, token_class::Char.new(s_value: "'!'")])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'keyword_end')])
        expect(lexer.next_token).to eq(['{', token_class::Token.new(s_value: '{')])

        lexer.status = :c_declaration
        lexer.end_symbol = '}'
        token = lexer.next_token
        expect(token).to eq([:C_DECLARATION, token_class::UserCode.new(s_value: " code 3 ")])
        expect(token[1].location).to eq Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 65, first_column: 58, last_line: 65, last_column: 66)
        lexer.status = :initial

        expect(lexer.next_token).to eq(['}', token_class::Token.new(s_value: '}')])
        expect(lexer.next_token).to eq(['%prec', token_class::Token.new(s_value: '%prec')])
        expect(lexer.next_token).to eq([:STRING, token_class::Str.new(s_value: '"="')])
        expect(lexer.next_token).to eq(['{', token_class::Token.new(s_value: '{')])
        lexer.status = :c_declaration
        lexer.end_symbol = '}'
        expect(lexer.next_token).to eq([:C_DECLARATION, token_class::UserCode.new(s_value: "")])
        lexer.status = :initial
        expect(lexer.next_token).to eq(['}', token_class::Token.new(s_value: '}')])
        expect(lexer.next_token).to eq(['|', token_class::Token.new(s_value: '|')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'keyword_class')])
        expect(lexer.next_token).to eq(['{', token_class::Token.new(s_value: '{')])

        lexer.status = :c_declaration
        lexer.end_symbol = '}'
        token = lexer.next_token
        expect(token).to eq([:C_DECLARATION, token_class::UserCode.new(s_value: " code 4 ")])
        expect(token[1].location).to eq Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 66, first_column: 23, last_line: 66, last_column: 31)
        lexer.status = :initial

        expect(lexer.next_token).to eq(['}', token_class::Token.new(s_value: '}')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'tSTRING')])
        expect(lexer.next_token).to eq([:CHARACTER, token_class::Char.new(s_value: "'?'")])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'keyword_end')])
        expect(lexer.next_token).to eq(['{', token_class::Token.new(s_value: '{')])

        lexer.status = :c_declaration
        lexer.end_symbol = '}'
        token = lexer.next_token
        expect(token).to eq([:C_DECLARATION, token_class::UserCode.new(s_value: " code 5 ")])
        expect(token[1].location).to eq Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 66, first_column: 58, last_line: 66, last_column: 66)
        lexer.status = :initial

        expect(lexer.next_token).to eq(['}', token_class::Token.new(s_value: '}')])
        expect(lexer.next_token).to eq(['%prec', token_class::Token.new(s_value: '%prec')])
        expect(lexer.next_token).to eq([:CHARACTER, token_class::Char.new(s_value: "'>'")])
        expect(lexer.next_token).to eq(['{', token_class::Token.new(s_value: '{')])
        lexer.status = :c_declaration
        lexer.end_symbol = '}'
        expect(lexer.next_token).to eq([:C_DECLARATION, token_class::UserCode.new(s_value: "")])
        lexer.status = :initial
        expect(lexer.next_token).to eq(['}', token_class::Token.new(s_value: '}')])
        expect(lexer.next_token).to eq([';', token_class::Token.new(s_value: ';')])
        expect(lexer.next_token).to eq([';', token_class::Token.new(s_value: ';')])
        expect(lexer.next_token).to eq([:IDENT_COLON, token_class::Ident.new(s_value: 'strings_1')])
        expect(lexer.next_token).to eq([':', token_class::Token.new(s_value: ':')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'string_1')])
        expect(lexer.next_token).to eq([';', token_class::Token.new(s_value: ';')])
        expect(lexer.next_token).to eq([:IDENT_COLON, token_class::Ident.new(s_value: 'strings_2')])
        expect(lexer.next_token).to eq([':', token_class::Token.new(s_value: ':')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'string_1')])
        expect(lexer.next_token).to eq(['|', token_class::Token.new(s_value: '|')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'string_2')])
        expect(lexer.next_token).to eq([';', token_class::Token.new(s_value: ';')])
        expect(lexer.next_token).to eq([:IDENT_COLON, token_class::Ident.new(s_value: 'string_1')])
        expect(lexer.next_token).to eq([':', token_class::Token.new(s_value: ':')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'string')])
        expect(lexer.next_token).to eq([';', token_class::Token.new(s_value: ';')])
        expect(lexer.next_token).to eq([:IDENT_COLON, token_class::Ident.new(s_value: 'string_2')])
        expect(lexer.next_token).to eq([':', token_class::Token.new(s_value: ':')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'string')])
        expect(lexer.next_token).to eq([:CHARACTER, token_class::Char.new(s_value: "'+'")])
        expect(lexer.next_token).to eq([';', token_class::Token.new(s_value: ';')])
        expect(lexer.next_token).to eq([:IDENT_COLON, token_class::Ident.new(s_value: 'string')])
        expect(lexer.next_token).to eq([':', token_class::Token.new(s_value: ':')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'tSTRING')])
        expect(lexer.next_token).to eq([';', token_class::Token.new(s_value: ';')])
        expect(lexer.next_token).to eq([:IDENT_COLON, token_class::Ident.new(s_value: 'unused')])
        expect(lexer.next_token).to eq([':', token_class::Token.new(s_value: ':')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'tNUMBER')])
        expect(lexer.next_token).to eq([';', token_class::Token.new(s_value: ';')])
        expect(lexer.next_token).to eq(['%%', token_class::Token.new(s_value: '%%')])
        expect(lexer.next_token).to eq(nil)
      end
    end

    context 'nullable.y' do
      it do
        path = fixture_path("common/nullable.y")
        text = File.read(path)
        grammar_file = Lrama::Lexer::GrammarFile.new(path, text)
        lexer = Lrama::Lexer.new(grammar_file)

        expect(lexer.next_token).to eq(['%require', token_class::Token.new(s_value: '%require')])
        expect(lexer.next_token).to eq([:STRING, token_class::Str.new(s_value: '"3.0"')])
        expect(lexer.next_token).to eq(['%{', token_class::Token.new(s_value: '%{')])

        lexer.status = :c_declaration
        lexer.end_symbol = '%}'
        token = lexer.next_token
        expect(token).to eq([:C_DECLARATION, token_class::UserCode.new(s_value: "\n// Prologue\n")])
        expect(token[1].location).to eq Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 7, first_column: 2, last_line: 9, last_column: 0)
        lexer.status = :initial

        expect(lexer.next_token).to eq(['%}', token_class::Token.new(s_value: '%}')])
        expect(lexer.next_token).to eq(['%token', token_class::Token.new(s_value: '%token')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'tNUMBER')])
        expect(lexer.next_token).to eq(['%%', token_class::Token.new(s_value: '%%')])
        expect(lexer.next_token).to eq([:IDENT_COLON, token_class::Ident.new(s_value: 'program')])
        expect(lexer.next_token).to eq([':', token_class::Token.new(s_value: ':')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'stmt')])
        expect(lexer.next_token).to eq([';', token_class::Token.new(s_value: ';')])
        expect(lexer.next_token).to eq([:IDENT_COLON, token_class::Ident.new(s_value: 'stmt')])
        expect(lexer.next_token).to eq([':', token_class::Token.new(s_value: ':')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'expr')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'opt_semicolon')])
        expect(lexer.next_token).to eq(['|', token_class::Token.new(s_value: '|')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'opt_expr')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'opt_colon')])
        expect(lexer.next_token).to eq(['|', token_class::Token.new(s_value: '|')])
        expect(lexer.next_token).to eq(['%empty', token_class::Token.new(s_value: '%empty')])
        expect(lexer.next_token).to eq([';', token_class::Token.new(s_value: ';')])
        expect(lexer.next_token).to eq([:IDENT_COLON, token_class::Ident.new(s_value: 'expr')])
        expect(lexer.next_token).to eq([':', token_class::Token.new(s_value: ':')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'tNUMBER')])
        expect(lexer.next_token).to eq([';', token_class::Token.new(s_value: ';')])
        expect(lexer.next_token).to eq([:IDENT_COLON, token_class::Ident.new(s_value: 'opt_expr')])
        expect(lexer.next_token).to eq([':', token_class::Token.new(s_value: ':')])
        expect(lexer.next_token).to eq(['|', token_class::Token.new(s_value: '|')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'expr')])
        expect(lexer.next_token).to eq([';', token_class::Token.new(s_value: ';')])
        expect(lexer.next_token).to eq([:IDENT_COLON, token_class::Ident.new(s_value: 'opt_semicolon')])
        expect(lexer.next_token).to eq([':', token_class::Token.new(s_value: ':')])
        expect(lexer.next_token).to eq(['|', token_class::Token.new(s_value: '|')])
        expect(lexer.next_token).to eq([:CHARACTER, token_class::Char.new(s_value: "';'")])
        expect(lexer.next_token).to eq([';', token_class::Token.new(s_value: ';')])
        expect(lexer.next_token).to eq([:IDENT_COLON, token_class::Ident.new(s_value: 'opt_colon')])
        expect(lexer.next_token).to eq([':', token_class::Token.new(s_value: ':')])
        expect(lexer.next_token).to eq(['%empty', token_class::Token.new(s_value: '%empty')])
        expect(lexer.next_token).to eq(['|', token_class::Token.new(s_value: '|')])
        expect(lexer.next_token).to eq([:CHARACTER, token_class::Char.new(s_value: "'.'")])
        expect(lexer.next_token).to eq([';', token_class::Token.new(s_value: ';')])
        expect(lexer.next_token).to eq(['%%', token_class::Token.new(s_value: '%%')])
        expect(lexer.next_token).to eq(nil)
      end
    end

    context 'precedence.y' do
      it do
        path = fixture_path("common/precedence.y")
        text = File.read(path)
        grammar_file = Lrama::Lexer::GrammarFile.new(path, text)
        lexer = Lrama::Lexer.new(grammar_file)
        expect(lexer.next_token).to eq(['%{', token_class::Token.new(s_value: '%{')])
        lexer.status = :c_declaration
        lexer.end_symbol = '%}'
        token = lexer.next_token
        expect(token).to eq([:C_DECLARATION, token_class::UserCode.new(s_value: "\n#include <stdio.h>\n#include <stdlib.h>\n\nint yylex(void);\nvoid yyerror(const char *s);\n")])
        lexer.status = :initial
        expect(lexer.next_token).to eq(['%}', token_class::Token.new(s_value: '%}')])
        expect(lexer.next_token).to eq(['%union', token_class::Token.new(s_value: '%union')])
        expect(lexer.next_token).to eq(['{', token_class::Token.new(s_value: '{')])
        lexer.status = :c_declaration
        lexer.end_symbol = '}'
        token = lexer.next_token
        expect(token).to eq([:C_DECLARATION, token_class::UserCode.new(s_value: "\n    int i;\n    void* p;\n")])
        lexer.status = :initial
        expect(lexer.next_token).to eq(['}', token_class::Token.new(s_value: '}')])
        expect(lexer.next_token).to eq(['%left', token_class::Token.new(s_value: '%left')])
        expect(lexer.next_token).to eq([:TAG, token_class::Tag.new(s_value: '<i>')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'PLUS')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'MINUS')])
        expect(lexer.next_token).to eq([:TAG, token_class::Tag.new(s_value: '<p>')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'ADD_OP')])
        expect(lexer.next_token).to eq(['%left', token_class::Token.new(s_value: '%left')])
        expect(lexer.next_token).to eq([:TAG, token_class::Tag.new(s_value: '<i>')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'MULT')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'DIV')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'MOD')])
        expect(lexer.next_token).to eq([:TAG, token_class::Tag.new(s_value: '<p>')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'MULT_OP')])
        expect(lexer.next_token).to eq(['%left', token_class::Token.new(s_value: '%left')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'DIV_OP')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'P_MULT_OP')])
        expect(lexer.next_token).to eq([:TAG, token_class::Tag.new(s_value: '<p>')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'P_DIV_OP')])
        expect(lexer.next_token).to eq(['%token', token_class::Token.new(s_value: '%token')])
        expect(lexer.next_token).to eq([:TAG, token_class::Tag.new(s_value: '<i>')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'NUMBER')])
        expect(lexer.next_token).to eq(['%token', token_class::Token.new(s_value: '%token')])
        expect(lexer.next_token).to eq([:TAG, token_class::Tag.new(s_value: '<i>')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'LPAREN')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'RPAREN')])
        expect(lexer.next_token).to eq(['%type', token_class::Token.new(s_value: '%type')])
        expect(lexer.next_token).to eq([:TAG, token_class::Tag.new(s_value: '<i>')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'expr')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'term')])
        expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'factor')])
        expect(lexer.next_token).to eq(['%%', token_class::Token.new(s_value: '%%')])
        expect(lexer.next_token).to eq([:IDENT_COLON, token_class::Ident.new(s_value: 'program')])
        expect(lexer.next_token).to eq([':', token_class::Token.new(s_value: ':')])
      end
    end

    it 'lexes structured semantic value tags' do
      tags = ["<value>", "<value.integer>", "<value.pointer->integer>"]
      grammar_file = Lrama::Lexer::GrammarFile.new("tags.y", tags.join(" "))
      lexer = Lrama::Lexer.new(grammar_file)

      tags.each do |tag|
        expect(lexer.next_token).to eq([:TAG, token_class::Tag.new(s_value: tag)])
      end
    end

    it 'rejects unsupported type and default tags' do
      ["<int *>", "<std::vector<int>>", "<*>", "<>"].each do |tag|
        grammar_file = Lrama::Lexer::GrammarFile.new("tags.y", tag)
        lexer = Lrama::Lexer.new(grammar_file)

        expect { lexer.next_token }.to raise_error(ParseError, /Unexpected token/)
      end
    end
  end

  context 'unexpected_token.y' do
    it do
      path = fixture_path("common/unexpected_token.y")
      text = File.read(path)
      grammar_file = Lrama::Lexer::GrammarFile.new("unexpected_token.y", text)
      lexer = Lrama::Lexer.new(grammar_file)

      expect { lexer.next_token }.to raise_error(ParseError, <<~MSG)
        unexpected_token.y:5:0: Unexpected token
           5 | @invalid
             | ^
      MSG
    end
  end

  it 'reports an unexpected token after indentation at its actual column' do
    grammar_file = Lrama::Lexer::GrammarFile.new("indented.y", "%%\nprogram:   \n    @@@ ;")
    lexer = Lrama::Lexer.new(grammar_file)

    expect { loop { lexer.next_token } }.to raise_error(ParseError, <<~MSG)
      indented.y:3:4: Unexpected token
         3 |     @@@ ;
           |     ^
    MSG
  end

  it 'reports columns as character offsets' do
    grammar_file = Lrama::Lexer::GrammarFile.new("multibyte.y", '"あ" @')
    lexer = Lrama::Lexer.new(grammar_file)

    expect { loop { lexer.next_token } }.to raise_error(ParseError, <<~MSG)
      multibyte.y:1:4: Unexpected token
         1 | "あ" @
           |     ^
    MSG
  end

  [%q('\''), %q('\"'), %q('\a'), %q('\?'), %q('\1'), %q('\12'), %q('\101'), %q('\x41')].each do |literal|
    it "lexes the escaped character literal #{literal.inspect}" do
      grammar_file = Lrama::Lexer::GrammarFile.new("character.y", "#{literal} NEXT")
      lexer = Lrama::Lexer.new(grammar_file)
      token = lexer.next_token

      expect(token).to eq([:CHARACTER, token_class::Char.new(s_value: literal)])
      expect(token[1].location).to eq Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 0, last_line: 1, last_column: literal.length)
      expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: "NEXT")])
      expect(lexer.next_token).to be_nil
    end
  end

  [
    ' int x; ',
    ' int x = 5 % 2; ',
    ' int x = 12 / 3 % 2;/* %} */',
    ' int x = 12/3; const char *s = "%}"; ',
    %q( const char *s = "%}"; char c = '%'; ),
    %q( const char *s = "\" a%}"; char c = '\''; ),
    ' /* %} */ int x; ',
  ].each do |code|
    it "lexes a single-line prologue containing #{code.inspect}" do
      grammar_file = Lrama::Lexer::GrammarFile.new("prologue.y", "%{#{code}%}")
      lexer = Lrama::Lexer.new(grammar_file)

      expect(lexer.next_token).to eq(['%{', token_class::Token.new(s_value: '%{')])
      lexer.status = :c_declaration
      lexer.end_symbol = '%}'
      token = lexer.next_token

      expect(token).to eq([:C_DECLARATION, token_class::UserCode.new(s_value: code)])
      expect(token[1].location).to eq Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 2, last_line: 1, last_column: 2 + code.length)
      lexer.status = :initial

      expect(lexer.next_token).to eq(['%}', token_class::Token.new(s_value: '%}')])
      expect(lexer.next_token).to be_nil
    end
  end

  [
    [' /* } */ { int x; } ', 1, 21],
    [' /* { */ int x; ', 1, 17],
    [' f(R"tag(a " b)tag"); ', 1, 23],
    [" // don't {\n int x; ", 2, 8],
    [" // }\n int x; ", 2, 8],
    [" // comment\\\n } ignored\n int x; ", 3, 8],
    [" // comment\\\r\n } ignored\r\n int x; ", 3, 8],
    [" /* あ\n } */ int x; ", 2, 13],
    [%q( const char *s = "\"//"; int x; ), 1, 33],
  ].each do |code, last_line, last_column|
    it "finds the action terminator after #{code.inspect}" do
      grammar_file = Lrama::Lexer::GrammarFile.new("action.y", "{#{code}};")
      lexer = Lrama::Lexer.new(grammar_file)

      expect(lexer.next_token).to eq(['{', token_class::Token.new(s_value: '{')])
      lexer.status = :c_declaration
      lexer.end_symbol = '}'
      token = lexer.next_token

      expect(token).to eq([:C_DECLARATION, token_class::UserCode.new(s_value: code)])
      expect(token[1].location).to eq Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 1, last_line: last_line, last_column: last_column)
      lexer.status = :initial

      expect(lexer.next_token).to eq(['}', token_class::Token.new(s_value: '}')])
      expect(lexer.next_token).to eq([';', token_class::Token.new(s_value: ';')])
      expect(lexer.next_token).to be_nil
    end
  end

  it 'rejects malformed character literals' do
    [%q(''), %q('''), %q('\'), %q('ab'), %q('\8'), %q('\x'), %q('\q'), %q('\1234'),
     %q('\u041'), %q('\U0000041'), "'\n'", "'\\\n'"].each do |literal|
      grammar_file = Lrama::Lexer::GrammarFile.new("character.y", literal)
      lexer = Lrama::Lexer.new(grammar_file)

      expect { lexer.next_token }.to raise_error(ParseError, /Unexpected token/)
    end
  end

  it 'preserves prologue terminators inside line and multiline comments' do
    code = "\n// %}\n/*\n%} */ int x; "
    grammar_file = Lrama::Lexer::GrammarFile.new("prologue.y", "%{#{code}%}")
    lexer = Lrama::Lexer.new(grammar_file)

    expect(lexer.next_token).to eq(['%{', token_class::Token.new(s_value: '%{')])
    lexer.status = :c_declaration
    lexer.end_symbol = '%}'
    token = lexer.next_token

    expect(token).to eq([:C_DECLARATION, token_class::UserCode.new(s_value: code)])
    expect(token[1].location).to eq Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 2, last_line: 4, last_column: 13)
    lexer.status = :initial

    expect(lexer.next_token).to eq(['%}', token_class::Token.new(s_value: '%}')])
    expect(lexer.next_token).to be_nil
  end

  [
    [%q( printf("\"}"); ), 1, 17],
    [%q( printf("\"{"); ), 1, 17],
    [%q( printf("\\\\"); { int x; } ), 1, 27],
    [" printf(\"あ\\\n\\\"}\"); ", 2, 7],
    [" printf(\"a\\\r\n\\\"}\"); ", 2, 7],
  ].each do |code, last_line, last_column|
    it "lexes an action containing an escaped C string in #{code.inspect}" do
      grammar_file = Lrama::Lexer::GrammarFile.new("escaped.y", "{#{code}};")
      lexer = Lrama::Lexer.new(grammar_file)

      expect(lexer.next_token).to eq(['{', token_class::Token.new(s_value: '{')])
      lexer.status = :c_declaration
      lexer.end_symbol = '}'
      token = lexer.next_token

      expect(token).to eq([:C_DECLARATION, token_class::UserCode.new(s_value: code)])
      expect(token[1].location).to eq Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 1, last_line: last_line, last_column: last_column)
      lexer.status = :initial

      expect(lexer.next_token).to eq(['}', token_class::Token.new(s_value: '}')])
      expect(lexer.next_token).to eq([';', token_class::Token.new(s_value: ';')])
      expect(lexer.next_token).to be_nil
    end
  end

  [%q("\""), %q("a\"b"), %q("\\\\"), %q("\n")].each do |literal|
    it "lexes the escaped string alias #{literal.inspect}" do
      grammar_file = Lrama::Lexer::GrammarFile.new("alias.y", "%token QUOTE #{literal} NEXT")
      lexer = Lrama::Lexer.new(grammar_file)

      expect(lexer.next_token).to eq(['%token', token_class::Token.new(s_value: '%token')])
      expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'QUOTE')])
      token = lexer.next_token

      expect(token).to eq([:STRING, token_class::Str.new(s_value: literal)])
      expect(token[1].location).to eq Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 13, last_line: 1, last_column: 13 + literal.length)
      expect(lexer.next_token).to eq([:IDENTIFIER, token_class::Ident.new(s_value: 'NEXT')])
      expect(lexer.next_token).to be_nil
    end
  end

  it 'points to an unterminated string in a rule action' do
    source = "%%\ns: %empty { f(\"foo); };\n"

    expect { Lrama::Parser.new(source, "action.y").parse }.to raise_error(ParseError, <<~ERROR)
      action.y:2:14: Unterminated string literal
         2 | s: %empty { f("foo); };
           |               ^
    ERROR
  end

  it 'does not consume the next action as part of an unterminated string' do
    source = <<~GRAMMAR
      %%
      s: 'a' { puts("a); }
       | 'b' { puts("b); };
    GRAMMAR

    expect { Lrama::Parser.new(source, "action.y").parse }
      .to raise_error(ParseError, /action\.y:2:14: Unterminated string literal/)
  end

  it 'rejects unterminated or multiline string aliases' do
    [%q("\"), "\"a\nb\"", "\"a\\\nb\""].each do |literal|
      grammar_file = Lrama::Lexer::GrammarFile.new("alias.y", literal)
      lexer = Lrama::Lexer.new(grammar_file)

      expect { lexer.next_token }.to raise_error(ParseError, /Unexpected token/)
    end
  end

  context 'unexpected_c_code.y' do
    it do
      grammar_file = Lrama::Lexer::GrammarFile.new("invalid.y", "@invalid")
      lexer = Lrama::Lexer.new(grammar_file)
      lexer.status = :c_declaration
      lexer.end_symbol = "%}"

      expect { lexer.next_token }.to raise_error(ParseError, <<~MSG)
        invalid.y:1:0: Unexpected code: @invalid
           1 | @invalid
             | ^~~~~~~~
        MSG
    end
  end

  it 'lex a line comment without newline' do
    grammar_file = Lrama::Lexer::GrammarFile.new("comment.y", "// foo")
    lexer = Lrama::Lexer.new(grammar_file)

    expect(lexer.next_token).to be_nil
  end

  it 'raises an error for an unterminated block comment' do
    ["/* unterminated\n%%\nprogram: ;", "/* unterminated\n%%\nprogram: ;\n"].each do |text|
      grammar_file = Lrama::Lexer::GrammarFile.new("comment.y", text)
      lexer = Lrama::Lexer.new(grammar_file)

      expect { Timeout.timeout(1) { lexer.next_token } }.to raise_error(ParseError, /Unterminated comment/)
    end
  end

  ['%}', '}', '\Z'].each do |end_symbol|
    ['/*', '/*/', '/* unterminated } %}', "/* unterminated\n/* still unterminated"].each do |code|
      it "rejects an unterminated C comment #{code.inspect} before #{end_symbol.inspect}" do
        grammar_file = Lrama::Lexer::GrammarFile.new("comment.y", code)
        lexer = Lrama::Lexer.new(grammar_file)
        lexer.status = :c_declaration
        lexer.end_symbol = end_symbol

        expect { lexer.next_token }.to raise_error(ParseError, /Unterminated comment/)
      end
    end
  end

  [
    'value / 2 % 3',
    '/**/value/2;/***/',
    'value /= 2; value %= 3;',
    'value / 2/* } */%3;',
    "value/2// }\n%3;",
    %q(value/2; const char *s = "/* } */";),
    'value/',
    'value%',
    'value\Z',
    '%}',
    '/%}',
    '"',
    '"unterminated\\',
  ].each do |code|
    it "preserves C operators and comments in #{code.inspect}" do
      grammar_file = Lrama::Lexer::GrammarFile.new("operators.y", code)
      lexer = Lrama::Lexer.new(grammar_file)
      lexer.status = :c_declaration
      lexer.end_symbol = '\Z'

      expect(lexer.next_token).to eq([:C_DECLARATION, token_class::UserCode.new(s_value: code)])
    end
  end

  it 'tracks action locations after multibyte comments and operators' do
    code = " value/2; /* あ\n } */value%3; "
    grammar_file = Lrama::Lexer::GrammarFile.new("operators.y", "{#{code}};")
    lexer = Lrama::Lexer.new(grammar_file)

    expect(lexer.next_token).to eq(['{', token_class::Token.new(s_value: '{')])
    lexer.status = :c_declaration
    lexer.end_symbol = '}'
    token = lexer.next_token

    expect(token).to eq([:C_DECLARATION, token_class::UserCode.new(s_value: code)])
    expect(token[1].location).to eq Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 1, last_line: 2, last_column: 14)
    lexer.status = :initial

    expect(lexer.next_token).to eq(['}', token_class::Token.new(s_value: '}')])
    expect(lexer.next_token).to eq([';', token_class::Token.new(s_value: ';')])
    expect(lexer.next_token).to be_nil
  end

  it 'lex a trailing space with newline' do
    grammar_file = Lrama::Lexer::GrammarFile.new("trailing_space.y", " \n%require")
    lexer = Lrama::Lexer.new(grammar_file)

    expect(lexer.next_token[1].location).to eq Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 2, first_column: 0, last_line: 2, last_column: 8)
  end

  it 'lexes c code until EOF for epilogue declarations' do
    grammar_file = Lrama::Lexer::GrammarFile.new("epilogue.y", <<~INPUT)
      static int yyerror(void) {
        return 0;
      }
    INPUT
    lexer = Lrama::Lexer.new(grammar_file)
    lexer.status = :c_declaration
    lexer.end_symbol = '\Z'

    expect(lexer.next_token).to eq([:C_DECLARATION, token_class::UserCode.new(s_value: <<~CODE.chomp)])
      static int yyerror(void) {
        return 0;
      }
    CODE
  end

  it 'lexes a rule name with a block comment before the colon as IDENT_COLON' do
    grammar_file = Lrama::Lexer::GrammarFile.new("commented_rule_lhs.y", <<~INPUT)
      %%
      stmt
        /* some block comment */
        :
    INPUT
    lexer = Lrama::Lexer.new(grammar_file)

    expect(lexer.next_token).to eq(['%%', token_class::Token.new(s_value: '%%')])
    expect(lexer.next_token).to eq([:IDENT_COLON, token_class::Ident.new(s_value: 'stmt')])
    expect(lexer.next_token).to eq([':', token_class::Token.new(s_value: ':')])
  end

  describe "an epilogue which is read without looking into it" do
    def lex(text, slow:)
      lexer = Lrama::Lexer.new(Lrama::Lexer::GrammarFile.new("epilogue.y", text))
      lexer.status = :c_declaration
      lexer.end_symbol = '\Z'
      type, token = slow ? lexer.lex_c_code_slow : lexer.next_token
      location = token.location
      [type, token.s_value, location.first_line, location.first_column, location.last_line, location.last_column,
       lexer.line, lexer.instance_variable_get(:@scanner).pos]
    rescue ParseError => e
      e.message
    end

    [
      "",
      "\n",
      "int x;",
      "int x;\n",
      "int x;\n\n",
      "int x;\r\n",
      "/* comment */\n",
      "/* comment */ int x; /* another */\n",
      "// line comment\n",
      "// line comment \\\n",
      "// line comment \\\r\n",
      "int x; \\\n",
      "\"/*\" int x;\n",
      "\"/*\" int x; /* comment */\n",
      "/* comment */ \"/*\"\n",
      "/* unterminated\n",
      "/*/\n",
      "/* a */ /*/\n",
      "'\\'' \"\\\"\" R\"x(/*)x\"\n",
      "é /* コメント */ é\n",
      "{ } %} %%\n",
    ].each do |text|
      it "reads #{text.inspect} as the definition of C code does" do
        expect(lex(text, slow: false)).to eq(lex(text, slow: true))
      end
    end

    it "does not include the newline at the end of the input" do
      expect(lex("int x;\n", slow: false)[1]).to eq("int x;")
      expect(lex("// comment \\\n", slow: false)[1]).to eq("// comment \\\n")
    end
  end
end
