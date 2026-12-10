# frozen_string_literal: true

RSpec.describe Lrama::Lexer::Token::UserCode do
  describe "#empty?" do
    it "ignores whitespace and comments but counts references, literals and operators" do
      expect(described_class.new(s_value: " /* $1 */ // @2\n ")).to be_empty
      ['$1', '""', "' '", '/', '@', '  ;'].each do |code|
        expect(described_class.new(s_value: code)).not_to be_empty
      end
    end
  end

  describe "#references" do
    it "recognizes a whole stack value only in generated inline actions" do
      text = 'a(yyvsp[1 + $:2])'
      user = described_class.new(s_value: text).references.fetch(0)
      generated = Lrama::Grammar::Inline::Action::GeneratedCode.new(s_value: text).references.fetch(0)

      expect([user.type, user.index, text[user.first_column...user.last_column]]).to eq([:index, 2, '$:2'])
      expect([generated.type, generated.index, text[generated.first_column...generated.last_column]]).to eq([:stack_value, 2, '(yyvsp[1 + $:2])'])
    end

    let(:grammar_file) { Lrama::Lexer::GrammarFile.new("test.y", "") }
    let(:location) { Lrama::Lexer::Location.new(grammar_file: grammar_file, first_line: 1, first_column: 0, last_line: 1, last_column: 2) }

    it "returns references in user code" do
      # $$
      references = Lrama::Lexer::Token::UserCode.new(s_value: " $$ ", location: location).references
      expect(references.count).to eq 1
      expect(references[0]).to eq Lrama::Grammar::Reference.new(type: :dollar, name: "$", ex_tag: nil, first_column: 1, last_column: 3)
      references = Lrama::Lexer::Token::UserCode.new(s_value: " $<long>$ ", location: location).references
      expect(references.count).to eq 1
      expect(references[0]).to eq Lrama::Grammar::Reference.new(type: :dollar, name: "$", ex_tag: Lrama::Lexer::Token::Tag.new(s_value: "<long>"), first_column: 1, last_column: 9)

      # $1
      references = Lrama::Lexer::Token::UserCode.new(s_value: " $1 ", location: location).references
      expect(references.count).to eq 1
      expect(references[0]).to eq Lrama::Grammar::Reference.new(type: :dollar, number: 1, index: 1, ex_tag: nil, first_column: 1, last_column: 3)
      references = Lrama::Lexer::Token::UserCode.new(s_value: " $<long>1 ", location: location).references
      expect(references.count).to eq 1
      expect(references[0]).to eq Lrama::Grammar::Reference.new(type: :dollar, number: 1, index: 1, ex_tag: Lrama::Lexer::Token::Tag.new(s_value: "<long>"), first_column: 1, last_column: 9)
      references = Lrama::Lexer::Token::UserCode.new(s_value: " $<value.integer>1 ", location: location).references
      expect(references.count).to eq 1
      expect(references[0]).to eq Lrama::Grammar::Reference.new(type: :dollar, number: 1, index: 1, ex_tag: Lrama::Lexer::Token::Tag.new(s_value: "<value.integer>"), first_column: 1, last_column: 18)

      # $foo
      references = Lrama::Lexer::Token::UserCode.new(s_value: " $foo ", location: location).references
      expect(references.count).to eq 1
      expect(references[0]).to eq Lrama::Grammar::Reference.new(type: :dollar, name: "foo", ex_tag: nil, first_column: 1, last_column: 5)
      references = Lrama::Lexer::Token::UserCode.new(s_value: " $<long>foo ", location: location).references
      expect(references.count).to eq 1
      expect(references[0]).to eq Lrama::Grammar::Reference.new(type: :dollar, name: "foo", ex_tag: Lrama::Lexer::Token::Tag.new(s_value: "<long>"), first_column: 1, last_column: 11)

      # $[expr.right]
      references = Lrama::Lexer::Token::UserCode.new(s_value: " $[expr.right] ", location: location).references
      expect(references.count).to eq 1
      expect(references[0]).to eq Lrama::Grammar::Reference.new(type: :dollar, name: "expr.right", ex_tag: nil, first_column: 1, last_column: 14)
      references = Lrama::Lexer::Token::UserCode.new(s_value: " $<long>[expr.right] ", location: location).references
      expect(references.count).to eq 1
      expect(references[0]).to eq Lrama::Grammar::Reference.new(type: :dollar, name: "expr.right", ex_tag: Lrama::Lexer::Token::Tag.new(s_value: "<long>"), first_column: 1, last_column: 20)

      # @$
      references = Lrama::Lexer::Token::UserCode.new(s_value: " @$ ", location: location).references
      expect(references.count).to eq 1
      expect(references[0]).to eq Lrama::Grammar::Reference.new(type: :at, name: "$", ex_tag: nil, first_column: 1, last_column: 3)

      # @1
      references = Lrama::Lexer::Token::UserCode.new(s_value: " @1 ", location: location).references
      expect(references.count).to eq 1
      expect(references[0]).to eq Lrama::Grammar::Reference.new(type: :at, number: 1, index: 1, ex_tag: nil, first_column: 1, last_column: 3)

      # @foo
      references = Lrama::Lexer::Token::UserCode.new(s_value: " @foo ", location: location).references
      expect(references.count).to eq 1
      expect(references[0]).to eq Lrama::Grammar::Reference.new(type: :at, name: "foo", ex_tag: nil, first_column: 1, last_column: 5)

      # @[expr.right]
      references = Lrama::Lexer::Token::UserCode.new(s_value: " @[expr.right] ", location: location).references
      expect(references.count).to eq 1
      expect(references[0]).to eq Lrama::Grammar::Reference.new(type: :at, name: "expr.right", ex_tag: nil, first_column: 1, last_column: 14)
    end

    ["\n", "\r\n"].each do |newline|
      it "ignores references in a continued line comment with #{newline.inspect}" do
        code = "$1; // comment\\#{newline}$9; @9; $:9;#{newline}$2;"
        references = described_class.new(s_value: code, location: location).references

        expect(references.map { |ref| [ref.type, ref.number] }).to eq([[:dollar, 1], [:dollar, 2]])
        expect(references.last.first_column).to eq(code.index('$2'))
      end
    end

    it "uses character offsets after multibyte comments and literals" do
      lexemes = %w[$$ $<long>$ $1 $<long>1 $foo $[expr.right] @$ @1 @foo @[expr.right] $:$ $:1 $:foo $:[expr.right]]
      code = "/* 日本 */\nputs(\"é🙂\"); #{lexemes.join('; ')};"

      references = described_class.new(s_value: code, location: location).references

      expect(references.map { |ref| code[ref.first_column...ref.last_column] }).to eq(lexemes)
    end

    it "ignores references in C literals and comments" do
      code = <<~'C'
        $1;
        printf("total $2 and @2 \"done\"");
        int character = '$3';
        // note $3 and @3
        $4; @4;
        /* note $5 and @5 */
      C

      references = Lrama::Lexer::Token::UserCode.new(s_value: code, location: location).references

      expect(references.map { |ref| [ref.type, ref.index] }).to eq([[:dollar, 1], [:dollar, 4], [:at, 4]])
    end
  end
end
