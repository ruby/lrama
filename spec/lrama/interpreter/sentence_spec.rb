# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Interpreter sentences" do
  let(:grammar) do
    path = fixture_path("interpreter/nonassoc.y")
    Lrama::Pipeline.new.build_grammar(File.read(path), path)
  end
  let(:sentence) { Lrama::Interpreter::Sentence.new(grammar) }

  it "reads token names, quoted aliases, character literals, and the start symbol" do
    tokens = sentence.token_numbers(%q{input: "a number" '<' NUM YYEOF})

    expect(tokens.map { |number| grammar.find_symbol_by_number!(number).name }).to eq(%w[NUM '<' NUM YYEOF])
  end

  it "reads %empty as an empty sentence" do
    expect(sentence.token_numbers("%empty")).to eq([])
    expect(sentence.token_numbers("input: %empty")).to eq([])
  end

  it "suggests a nearby spelling for an unknown token" do
    expect { sentence.token_numbers("NUN") }.to raise_error(ArgumentError, /unknown token.*NUN.*NUM/)
  end

  it "requires whitespace between token spellings" do
    expect { sentence.token_numbers(%q{NUM'<'NUM}) }.to raise_error(ArgumentError, /whitespace/)
  end

  it "rejects a start symbol other than the grammar's start symbol" do
    expect { sentence.token_numbers("expr: NUM") }.to raise_error(ArgumentError, /start symbol.*expr.*input/)
  end

  it "rejects tokens after explicit EOF, including an EOF alias" do
    expect { sentence.token_numbers(%q{NUM "end of file" NUM}) }.to raise_error(ArgumentError, /after YYEOF/)
  end
end
