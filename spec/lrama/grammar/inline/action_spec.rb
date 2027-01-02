# frozen_string_literal: true

RSpec.describe Lrama::Grammar::Inline::Action do
  let(:pipeline) { Lrama::Pipeline.new }

  it "shares a midrule action only among alternatives of the same inline call" do
    grammar = pipeline.build_grammar(<<~YACC, "inline.y")
      %rule %inline suffix: 'a' | 'a' 'b';
      %%
      start: 'x' { consume(); } suffix
           | 'x' { consume(); } 'c';
    YACC

    expect(pipeline.compute_states(grammar).rr_conflicts_count).to eq(0)
    expect(grammar.rules.count { |rule| rule.lhs.midrule? }).to eq(2)
  end

  it "does not add a conflict when an empty inline alternative precedes a midrule action" do
    grammar = pipeline.build_grammar(<<~YACC, "inline.y")
      %locations
      %union { int i; }
      %token <i> A X B C
      %%
      start: ioption(A) X { $<i>$ = 0; } B { } | X C;
    YACC

    expect(pipeline.compute_states(grammar).sr_conflicts_count).to eq(0)
  end

  it "does not add a conflict by evaluating an inline value before an unrelated midrule action" do
    grammar = pipeline.build_grammar(<<~YACC, "inline.y")
      %union { int i; }
      %token <i> A X B C
      %rule %inline value <i>: A { $$ = $1 * 10; };
      %%
      start: value X { $<i>$ = 0; } B { consume($1); } | A X C;
    YACC

    expect(pipeline.compute_states(grammar).sr_conflicts_count).to eq(0)
    expect(grammar.rules.find { |rule| rule.lhs.name == "start" }.translated_code(grammar)).to include("consume(yyinline_1.i)")
  end

  it "does not save a location when the midrule only reads a forwarded token value" do
    grammar = pipeline.build_grammar(<<~YACC, "inline.y")
      %locations
      %token A X B C
      %rule %inline moved: %empty { @$.last_line += 1; };
      %rule %inline forwarded: A;
      %%
      start: moved forwarded X { consume($2); } B | A X C;
    YACC

    expect(pipeline.compute_states(grammar).sr_conflicts_count).to eq(0)
  end

  it "does not enable locations for a midrule action that follows an inline rule" do
    grammar = pipeline.build_grammar(<<~YACC, "inline.y")
      %token A
      %rule %inline group: '(' A ')';
      %%
      start: group { consume(); } A;
    YACC

    expect(grammar.locations).to be_falsey
  end

  it "uses a %type declaration for an inline semantic value" do
    grammar = pipeline.build_grammar(<<~YACC, "inline.y")
      %union { int i; }
      %token <i> A
      %type <i> value
      %rule %inline value: A { $$ = $1 + 1; };
      %%
      start: value { consume($1); };
    YACC

    expect(grammar.rules.last.translated_code(grammar)).to include("consume(yyinline_1.i)")
  end

  it "refers to the symbol whose value an inline rule passes on" do
    grammar = pipeline.build_grammar(<<~YACC, "inline.y")
      %union { int i; }
      %token <i> A
      %%
      start: 'x' delimited('(', A, ')') { consume($2, $:2, @2); } A { finish($2, $:2, $4); };
    YACC

    midrule, start = grammar.rules.last(2).map { |rule| rule.translated_code(grammar) }
    expect(midrule).to include("consume((yyvsp[-1].i), (-1 - 1), ")
    expect(start).to include("finish((yyvsp[-3].i), (-3 - 1), (yyvsp[0].i));")
    expect(pipeline.compute_states(grammar).sr_conflicts_count).to eq(0)
  end

  it "rejects ambiguous names in a forwarding action" do
    source = <<~YACC
      %token A
      %rule %inline copy(X): X X { $$ = $X; };
      %%
      start: copy(A);
    YACC

    expect { pipeline.build_grammar(source, "inline.y") }.to raise_error(/Referring symbol `X` is duplicated/)
  end

  it "converts the value when the tag of the use names another member" do
    grammar = pipeline.build_grammar(<<~YACC, "inline.y")
      %union { int i; long l; }
      %token <i> A
      %%
      start: preceded('+', A)<l> { consume($1); };
    YACC

    expect(grammar.rules.last.translated_code(grammar)).to include("yyinline_1.l = (yyvsp[0].i);", "consume(yyinline_1.l);")
  end

  it "gives an empty alternative without an action the value zero" do
    grammar = pipeline.build_grammar(<<~YACC, "inline.y")
      %union { int i; }
      %token <i> A
      %%
      start: ioption(A)<i> '.' { consume($1); } | '-' ioption(A) '.';
    YACC

    empty, present, unread, = grammar.rules.drop(1).map { |rule| rule.translated_code(grammar).to_s }
    expect(empty).to include("static YYSTYPE yyzero; yyinline_1 = yyzero;", "consume(yyinline_1.i);")
    expect(present).to include("consume((yyvsp[-1].i));")
    expect(unread).not_to include("yyzero")
  end

  it "locates a missing tag in the source of the enclosing action" do
    source = <<~YACC
      %union { int i; }
      %rule %inline helper: '(' value ')' { $$ = $2; };
      %%
      start: helper { consume($1); };
      value: '1';
    YACC

    grammar = pipeline.build_grammar(source, "inline.y")
    expect { grammar.rules.each { |rule| rule.translated_code(grammar) } }.to raise_error(/\Ainline\.y:4:15: Tag is not specified for '\$2'/)
  end

  ["", "/* keep the default value */"].each do |action|
    it "keeps the default value of a typed inline rule with an empty action #{action.inspect}" do
      grammar = pipeline.build_grammar(<<~YACC, "inline.y")
        %union { int i; }
        %token <i> A
        %rule %inline value <i>: A { #{action} };
        %%
        start: value { consume($1); };
      YACC

      expect(grammar.rules.last.translated_code(grammar)).to include("consume((yyvsp[0].i))")
    end
  end

  it "rejects reading the default value of a typed inline production with no symbols" do
    source = <<~YACC
      %union { int i; }
      %token <i> A
      %rule %inline value <i>: %empty { };
      %%
      start: value A { consume($1); };
    YACC

    expect { pipeline.build_grammar(source, "inline.y") }.to raise_error(/inline rule 'value'.*assign.*\$\$/)
  end

  it "reports the extra reduction when a midrule action needs the inline value and conflict validation fails" do
    source = <<~YACC
      %expect 0
      %token A X B C
      %rule %inline value: A { $$ = $1 * 10; };
      %%
      start: value X { consume($1); } B { consume($1); } | A X C;
    YACC
    allow(STDIN).to receive(:read).and_return(source)
    command = Lrama::Command.new(["-W", "-o", File::NULL, "-", "inline.y"])

    expect {
      expect { command.run }.to raise_error(SystemExit)
    }.to output(/inline rule 'value' uses an additional reduction/).to_stderr_from_any_process
  end
end
