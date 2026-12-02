# frozen_string_literal: true

RSpec.describe Lrama::Tracer::OnlyExplicitRules do
  describe "#trace" do
    let(:path) { "common/basic.y" }
    let(:y) { File.read(fixture_path(path)) }
    let(:grammar) do
      grammar = Lrama::Parser.new(y, path).parse
      grammar.prepare
      grammar.validate!
      grammar
    end

    context "when rules: true and only_explicit: true" do
      it "prints the only explicit rules" do
        expect do
          described_class.new(STDERR, rules: true, only_explicit: true).trace(grammar)
        end.to output(<<~RULES).to_stderr_from_any_process
          Grammar rules:
          $accept -> program EOI
          program -> class
          program -> '+' strings_1
          program -> '-' strings_2
          class -> keyword_class tSTRING keyword_end
          class -> keyword_class tSTRING '!' keyword_end
          class -> keyword_class tSTRING '?' keyword_end
          strings_1 -> string_1
          strings_2 -> string_1
          strings_2 -> string_2
          string_1 -> string
          string_2 -> string '+'
          string -> tSTRING
          unused -> tNUMBER
        RULES
      end
    end

    context "when rules: false and only_explicit: true" do
      it "prints the only explicit rules" do
        expect do
          described_class.new(STDERR, rules: false, only_explicit: true).trace(grammar)
        end.to output(<<~RULES).to_stderr_from_any_process
          Grammar rules:
          $accept -> program EOI
          program -> class
          program -> '+' strings_1
          program -> '-' strings_2
          class -> keyword_class tSTRING keyword_end
          class -> keyword_class tSTRING '!' keyword_end
          class -> keyword_class tSTRING '?' keyword_end
          strings_1 -> string_1
          strings_2 -> string_1
          strings_2 -> string_2
          string_1 -> string
          string_2 -> string '+'
          string -> tSTRING
          unused -> tNUMBER
        RULES
      end
    end

    context "with midrule actions, empty rules and nonproductive rules" do
      let(:y) do
        <<~YACC
          %rule wrap(X): X;
          %%
          start: 'a' { setup(); } empty | chain | wrap('@');
          empty: %empty;
          chain: 'x' chain;
        YACC
      end

      it "hides only the generated midrule actions" do
        expect do
          described_class.new(STDERR, only_explicit: true).trace(grammar)
        end.to output(<<~RULES).to_stderr_from_any_process
          Grammar rules:
          $accept -> start YYEOF
          start -> 'a' empty
          start -> chain
          wrap_'@' -> '@'
          start -> wrap_'@'
          empty -> ε
          chain -> 'x' chain
        RULES
      end
    end

    context "when only_explicit: false" do
      it 'does not print anything' do
        expect do
          described_class.new(STDERR, only_explicit: false).trace(grammar)
        end.to_not output.to_stderr_from_any_process
      end
    end

    context 'when empty options' do
      it 'does not print anything' do
        expect do
          described_class.new(STDERR).trace(grammar)
        end.to_not output.to_stderr_from_any_process
      end
    end
  end
end
