# frozen_string_literal: true

require "timeout"

RSpec.describe Lrama::Grammar::Inline::Validator do
  it "rejects a cycle exposed by substituting an inline rule's argument" do
    grammar = Lrama::Parser.new(<<~YACC, "cycle.y").parse
      %token NUM
      %%
      start: bar ;
      %rule %inline identity(X): X ;
      %rule %inline bar: NUM | identity(bar) ;
    YACC

    expect { Timeout.timeout(1) { grammar.prepare } }.to raise_error(
      described_class::RecursiveInlineError, /cycle\.y:5:.*bar/
    )
  end

  it "rejects recursive expansion when successive calls grow the argument" do
    grammar = Lrama::Parser.new(<<~YACC, "growing.y").parse
      %token NUM
      %%
      start: grow(NUM) ;
      %rule %inline identity(X): X ;
      %rule %inline grow(X): identity(grow(identity(X))) ;
    YACC

    expect { Timeout.timeout(1) { grammar.prepare } }.to raise_error(
      described_class::RecursiveInlineError, /growing\.y:5:.*grow/
    )
  end

  it "expands nested uses of the same parameterized inline rule" do
    grammar = Lrama::Parser.new(<<~YACC, "nested.y").parse
      %token NUM
      %%
      start: twice ;
      %rule %inline identity(X): X ;
      %rule %inline twice: identity(identity(NUM)) ;
    YACC

    grammar.prepare
    expect(grammar.rules.last.rhs.map(&:name)).to eq(["NUM"])
  end

  it "ignores cyclic arguments discarded during inlining" do
    grammar = Lrama::Parser.new(<<~YACC, "discarded.y").parse
      %token NUM
      %%
      start: bar ;
      %rule %inline discard(X): NUM ;
      %rule %inline bar: discard(bar) ;
    YACC

    grammar.prepare
    expect(grammar.rules.last.rhs.map(&:name)).to eq(["NUM"])
  end

  it "rejects an explicitly declared inline start symbol even with inlining disabled" do
    grammar = Lrama::Parser.new(<<~YACC, "start.y").parse
      %token NUM
      %start inline_start
      %%
      fallback: NUM ;
      %rule %inline inline_start: NUM ;
    YACC
    grammar.no_inline = true

    expect { grammar.prepare }.to raise_error(described_class::StartSymbolInlineError, /start\.y:2:7: Start symbol 'inline_start'/)
  end
end
