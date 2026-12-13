# frozen_string_literal: true

require "lrama/error_reporting/syntax/parser"

RSpec.describe Lrama::ErrorReporting::Syntax::Parser do
  def parse(source)
    described_class.parse(source, "example.errors")
  end

  it "parses an item filter on a reduced packet field" do
    spec = parse(<<~'SPEC')
      %{ /* %} */ int prelude; %}
      rule diagnose(const char *source, void (*emit)(int)) = parse error (packet)
      | key=KEY; [value / entry: KEY value . END] @ SEP, first(option(key))
        %partial { if (source) { emit('}'); } /* } */ }
      | / packet: . KEY @ KEY
      | { fallback(); }
      rule other = parse
      | { } ;
      %{ int epilogue; %}
    SPEC
    expect(spec.prologue).to include("int prelude;")
    expect(spec.epilogue).to include("int epilogue;")
    diagnostic = spec.rules.first
    expect([diagnostic.name, diagnostic.params, diagnostic.start, diagnostic.line]).
      to eq(["diagnose", "const char *source, void (*emit)(int)", "packet", 2])
    clause = diagnostic.clauses.first
    expect(clause.partial).to be(true)
    expect([clause.line, clause.action_line]).to eq([3, 4])
    expect(clause.action).to eq(" if (source) { emit('}'); } /* } */ ")
    expect(clause.patterns.first.expr).to eq(
      [:seq, [:capture, "key", [:symbol, "KEY"]],
       [:reduce, [:seq, [:symbol, "value"], [:filter, "entry", ["KEY", "value", ".", "END"]]]]])
    expect(clause.patterns.first.lookahead).to eq([[:token, "SEP"], [:first, "option(key)"]])
    expect(diagnostic.clauses.last.patterns.map(&:expr)).to eq([[:filter, "packet", [".", "KEY"]], [:empty]])
    expect(spec.rules.last.name).to eq("other")
  end

  it "preserves choice, repetitions, captures, parameterized and literal symbols" do
    spec = parse(%q{rule r = parse | (("+" | option(pair(X, 'a')))*; _?); x=[[expr]]; _** {}})
    expect(spec.rules.first.clauses.first.patterns.first.expr).to eq(
      [:seq, [:seq, [:seq, [:star, [:alt, [:symbol, '"+"'], [:symbol, "option(pair(X,'a'))"]]],
                     [:optional, [:any]]], [:capture, "x", [:longest_reduce, [:symbol, "expr"]]]],
       [:longest_star, [:any]]])
  end

  it "uses grammar identifiers for symbols and C identifiers for rule and capture names" do
    source = "rule report = parse (my-list) | x=[.start / my-list: value.one .] @ tok-en {}"
    rule = parse(source).rules.first
    expect(rule.start).to eq("my-list")
    expect(rule.clauses.first.patterns.first.expr).to eq(
      [:capture, "x", [:reduce, [:seq, [:symbol, ".start"], [:filter, "my-list", ["value.one", "."]]]]])
    expect { parse("rule my-rule = parse | {}") }.to raise_error(Lrama::ErrorReporting::Syntax::Error)
    expect { parse("rule r = parse | my.name=x {}") }.to raise_error(Lrama::ErrorReporting::Syntax::Error)
  end

  it "accepts terminals named underscore and dot in a lookahead constraint" do
    pattern = parse("rule r = parse | _ @ _, . {}").rules.first.clauses.first.patterns.first
    expect(pattern.expr).to eq([:any])
    expect(pattern.lookahead).to eq([[:token, "_"], [:token, "."]])
  end

  it "leaves C++ raw strings intact in actions and prologues" do
    spec = parse(<<~'SPEC')
      %{ auto text = R"end(%} " // )end"; %}
      rule r = parse | x=X { emit(u8R"delim(" } $x @x)delim", $x); }
    SPEC
    expect(spec.prologue).to include('R"end(%} " // )end"')
    action = Lrama::ErrorReporting::Syntax::Lexer.rewrite_references(spec.rules.first.clauses.first.action) { "value" }
    expect(action).to eq(' emit(u8R"delim(" } $x @x)delim", value); ')
  end

  it "preserves quoted digit separators and adjacent capture references in C fragments" do
    spec = parse(<<~'SPEC')
      %{ int limit = 1'000; %}
      rule r = parse | x=X { emit(0xF'AB, $x, 0b10'01, u8'a', '$', 1.0e-1'0); }
    SPEC
    expect(spec.prologue).to include("1'000")
    action = Lrama::ErrorReporting::Syntax::Lexer.rewrite_references(spec.rules.first.clauses.first.action) { "value" }
    expect(action).to eq(" emit(0xF'AB, value, 0b10'01, u8'a', '$', 1.0e-1'0); ")
  end

  it "reports an unexpected action without printing the C code" do
    expect { parse("rule r = parse\n| expr @ { long_action(); }") }.to raise_error(
      Lrama::ErrorReporting::Syntax::Error, /example\.errors:2:10: unexpected action\z/
    )
  end

  it "allows empty item filters" do
    clauses = parse("rule r = parse | / {} | / lhs: {}").rules.first.clauses
    expect(clauses.map { |c| c.patterns.first.expr }).to eq([[:filter, nil, []], [:filter, "lhs", []]])
  end

  it "accepts explicit sequencing before an item filter" do
    expr = parse("rule diagnose = parse | x=X; / item: X . {}").rules.first.clauses.first.patterns.first.expr
    expect(expr).to eq([:seq, [:capture, "x", [:symbol, "X"]], [:filter, "item", ["X", "."]]])
  end

  it "preserves source positions in syntax and C fragment errors" do
    expect { parse("rule r = parse\n| (a; ) {}") }.to raise_error(Lrama::ErrorReporting::Syntax::Error, /example.errors:2:7/)
    expect { parse("rule r = parse\n| { /*") }.to raise_error(Lrama::ErrorReporting::Syntax::Error, /example.errors:2:5: unterminated/)
    expect { parse("rule r = parse\n| (") }.to raise_error(Lrama::ErrorReporting::Syntax::Error, /example.errors:2:4/)
  end

  it "warns at and ignores an unreachable clause" do
    spec = nil
    expect { spec = parse("rule r = parse\n| _ {.}\n| {}") }.to output(/example.errors:2:.*unreachable/).to_stderr
    expect(spec.rules.first.clauses.map(&:number)).to eq([2])
  end

  it "only substitutes capture references in C expressions" do
    code = <<~'C'
      emit($x, @x, $<val.i>x, "$x", '\''); /* @x */ // $<val>x
    C
    result = Lrama::ErrorReporting::Syntax::Lexer.rewrite_references(code) do |kind, name, tag|
      [kind, tag, name].compact.join("_")
    end
    expect(result).to eq(<<~'C')
      emit(value_x, location_x, value_val.i_x, "$x", '\''); /* @x */ // $<val>x
    C
  end
end
