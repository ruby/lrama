# frozen_string_literal: true

RSpec.describe "Lrama::Pipeline" do
  it "computes the same states as the command reports" do
    path = sample_path("calc.y")
    Dir.mktmpdir do |dir|
      report = File.join(dir, "calc.output")
      Lrama::Command.new(["-o", File.join(dir, "calc.c"), "--report-file=#{report}", path]).run
      pipeline = Lrama::Pipeline.new
      grammar = pipeline.build_grammar(File.read(path), path)
      states = pipeline.compute_states(grammar)

      expect(File.read(report).scan(/^State (\d+)$/).flatten.map(&:to_i)).to eq(states.states.map(&:id))
    end
  end

  it "keeps grammar directives local to each input" do
    defines = {}.freeze
    pipeline = Lrama::Pipeline.new(define: defines)
    ielr = pipeline.build_grammar("%define lr.type ielr\n%%\nstart: %empty;", "ielr.y")
    lalr = pipeline.build_grammar("%%\nstart: %empty;", "lalr.y")
    expect(ielr).to be_ielr_defined
    expect(lalr).not_to be_ielr_defined
  end

  it "rejects an api.prefix that is not a C identifier" do
    pipeline = Lrama::Pipeline.new(define: { "api.prefix" => "invalid-prefix" })
    expect { pipeline.build_grammar("%%\nstart: %empty;", "prefix.y") }
      .to raise_error(/invalid value for %define api\.prefix/)
  end

  describe "%define api.token.raw" do
    let(:pipeline) { Lrama::Pipeline.new }

    it "uses symbol numbers for tokens while preserving a named end-of-input token" do
      grammar = pipeline.build_grammar(<<~YACC, "raw.y")
        %define api.token.raw
        %token END 0 NUMBER 301
        %%
        start: NUMBER;
      YACC

      expect(grammar.terms.map { |term| [term.name, term.token_id] }).to eq(
        [["END", 0], ["YYerror", 1], ["YYUNDEF", 2], ["NUMBER", 3]]
      )
    end

    ["", "true", '""', '"true"', "{}", "{true}"].each do |value|
      it "enables raw token numbers with #{value.inspect}" do
        grammar = pipeline.build_grammar("%define api.token.raw #{value}\n%token NUMBER\n%%\nstart: NUMBER;", "raw.y")

        expect(grammar.terms.last.token_id).to eq(3)
      end
    end

    ["false", '"false"', "{false}"].each do |value|
      it "keeps normal token numbers and allows character literals with #{value.inspect}" do
        grammar = pipeline.build_grammar("%define api.token.raw #{value}\n%%\nstart: '+';", "normal.y")

        expect(grammar.terms.last.token_id).to eq(43)
        expect(grammar.undef_symbol.token_id).to eq(257)
      end
    end

    it "rejects invalid Boolean values" do
      expect { pipeline.build_grammar("%define api.token.raw yes\n%%\nstart: %empty;", "raw.y") }
        .to raise_error(/invalid value for %define Boolean variable 'api\.token\.raw'/)
    end

    it "rejects character literals in raw mode" do
      expect { pipeline.build_grammar("%define api.token.raw\n%%\nstart: '+';", "raw.y") }
        .to raise_error(/character literal '\+' cannot be used with %define api\.token\.raw/)
    end
  end
end
