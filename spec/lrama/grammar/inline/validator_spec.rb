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

  it "checks the applied arity when an overloaded rule is passed as an argument" do
    grammar = Lrama::Parser.new(<<~YACC, "overload.y").parse
      %token NUM
      %%
      start: loop(NUM);
      %rule %inline apply(F, X): F(X);
      %rule %inline loop(X, Y): X Y;
      %rule %inline loop(X): apply(loop, X);
    YACC

    expect { Timeout.timeout(1) { grammar.prepare } }.to raise_error(
      described_class::RecursiveInlineError, /loop\(NUM\)/
    )
  end

  it "rejects a cycle created by applying a rule to itself" do
    grammar = Lrama::Parser.new(<<~YACC, "apply.y").parse
      %rule %inline apply(F): F(F);
      %%
      start: apply(apply);
    YACC

    expect { Timeout.timeout(1) { grammar.prepare } }.to raise_error(
      described_class::RecursiveInlineError, /apply\(apply\)/
    )
  end

  ["a X", "X | a"].each do |body|
    it "rejects a cycle through a rule without parameters when an applied rule expands to #{body}" do
      grammar = Lrama::Parser.new(<<~YACC, "applied.y").parse
        %token NUM
        %rule %inline a: apply(w);
        %rule %inline apply(F): F(NUM);
        %rule %inline w(X): #{body};
        %%
        start: a;
      YACC

      expect { Timeout.timeout(1) { grammar.prepare } }.to raise_error(
        described_class::RecursiveInlineError, /applied\.y:4:.*Recursive inline definition detected: a\./
      )
    end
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
