# frozen_string_literal: true

RSpec.describe Lrama::Grammar::LexTie do
  include PslrFamilyHelper

  def ties_for(declarations)
    grammar = build_grammar(<<~GRAMMAR, "lex_tie.y")
      %define lr.type pslr
      %token-pattern IF /if/ OTHER /other/ ID /[a-z]+/
      %symbol-set keywords IF
      #{declarations.join("\n")}
      %%
      start: ID;
    GRAMMAR
    grammar.finalize_lexical_ties!(Lrama::ScannerFSA.new(grammar.token_patterns))
    grammar.lex_tie
  end

  it "lets the most specific declaration resolve a pair in any order" do
    ["%lex-no-tie ID yyall", "%lex-tie ID keywords", "%lex-tie ID IF"].permutation do |declarations|
      ties = ties_for(declarations)
      expect(ties.tied?("ID", "IF")).to be true
      expect(ties.no_tie?("ID", "OTHER")).to be true
    end
  end

  it "rejects opposing declarations tied at the highest specificity" do
    expect { ties_for(["%lex-no-tie ID yyall", "%lex-tie ID keywords"]) }
      .to raise_error(RuntimeError, /%lex-tie and %lex-no-tie conflict for ID IF/)
  end

  it "overrides a no-tie only when every edge on a connecting path is more specific" do
    declarations = ["%lex-tie ID IF", "%lex-tie IF OTHER", "%lex-no-tie ID yyall"]
    declarations.permutation do |order|
      ties = ties_for(order)
      expect(ties.tied?("ID", "OTHER")).to be true
      expect(ties.no_tie?("ID", "OTHER")).to be false
    end

    expect do
      ties_for(["%symbol-set rest OTHER", "%lex-tie ID keywords", "%lex-tie IF OTHER", "%lex-no-tie ID rest"])
    end.to raise_error(RuntimeError, /%lex-no-tie ID OTHER conflicts/)
  end

  it "keeps literals used in token declarations and lexical ties when expanding yyall" do
    grammar = build_grammar(<<~GRAMMAR, "literal_ties.y")
      %define lr.type pslr
      %token-pattern ID /[a-z]+/
      %left 'a' 'b' 'c' 'd' 'e' 'f'
      %token 'a'
      %symbol-set letters 'b'
      %lex-tie ID 'c'
      %lexer-context CTX 'd'
      %lex-no-tie ID yyall
      %%
      start: ID %prec 'f' | 'e';
    GRAMMAR
    grammar.synthesize_implicit_literal_token_patterns!
    grammar.finalize_lexical_ties!(Lrama::ScannerFSA.new(grammar.token_patterns))
    expect(grammar.token_patterns.map(&:name)).to contain_exactly("ID", "'a'", "'b'", "'c'", "'d'", "'e'")
    expect(grammar.lex_tie.no_tie?("ID", "'f'")).to be false
  end
end
