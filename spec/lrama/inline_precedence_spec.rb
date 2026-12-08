# frozen_string_literal: true

RSpec.describe Lrama::Grammar::Inline::Resolver do
  let(:source) do
    <<~YACC
      %left '-'
      %nonassoc UMINUS
      %rule %inline neg: '-' expr %prec UMINUS ;
      %%
      expr: 'n' | #{production} ;
    YACC
  end

  let(:grammar) { Lrama::Parser.new(source, "precedence.y").parse }

  context "when the inline symbol is last" do
    let(:production) { "neg { $$ = $1; }" }

    it "keeps its explicit precedence on the expanded production" do
      grammar.prepare
      expect(grammar.rules.last.precedence_sym.name).to eq("UMINUS")
    end
  end

  context "when a symbol follows the inline symbol" do
    let(:production) { "neg '!'" }

    it "rejects the inline precedence at the call site" do
      expect { grammar.prepare }.to raise_error(/precedence\.y:5:12: .*%prec.*'neg'.*last/)
    end
  end

  context "when the enclosing production has its own precedence" do
    let(:production) { "neg %prec '-'" }

    it "rejects the two precedence annotations at the call site" do
      expect { grammar.prepare }.to raise_error(/precedence\.y:5:12: .*%prec.*'neg'.*already has %prec/)
    end
  end
end
