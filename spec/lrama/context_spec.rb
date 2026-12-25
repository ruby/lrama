# frozen_string_literal: true

RSpec.describe Lrama::Context do
  it 'omits character literals from token enums regardless of their token number' do
    grammar = Lrama::Parser.new(<<~'GRAMMAR', "character.y").parse
      %token '\x41' 300
      %%
      start: '\377' '\x41';
    GRAMMAR
    grammar.prepare
    grammar.validate!
    states = Lrama::States.new(grammar, Lrama::Tracer.new(Lrama::Logger.new))
    states.compute
    context = Lrama::Context.new(states)

    expect(context.yytokentype.map(&:first)).to eq(["YYEMPTY", "YYEOF", "YYerror", "YYUNDEF"])
    expect(context.yytranslate[255]).to eq(grammar.find_symbol_by_s_value!(%q('\377')).number)
    expect(context.yytranslate[300]).to eq(grammar.find_symbol_by_s_value!(%q('\x41')).number)
  end

  it 'lists the tokens which a state accepts, without errors of %nonassoc' do
    grammar = Lrama::Parser.new(<<~'GRAMMAR', "accepted.y").parse
      %define lr.type pslr
      %nonassoc '='
      %%
      start: expr;
      expr: 'n' | expr '=' expr;
    GRAMMAR
    grammar.prepare
    grammar.validate!
    states = Lrama::States.new(grammar, Lrama::Tracer.new(Lrama::Logger.new))
    states.compute
    states.compute_pslr
    accepted = Lrama::Context.new(states).accepted_token_bits.map do |bits|
      states.terms.select { |term| bits[term.number] == 1 }.map(&:display_name)
    end
    after = ->(*names) { names.inject(states.states.first) { |state, name| state.transition(grammar.find_symbol_by_s_value!(name)) }.id }

    expect(accepted[0]).to eq(["'n'"])
    expect(accepted[after.call("'n'")]).to eq([])
    expect(accepted[after.call("expr")]).to eq(['"end of file"', "'='"])
    expect(accepted[after.call("expr", "'='", "expr")]).to eq(['"end of file"'])
  end

  it 'keeps additional aliases as distinct anonymous tokens with valid enums' do
    grammar = Lrama::Parser.new(<<~'GRAMMAR', "redeclared_alias.y").parse
      %token <i> PLUS "+"
      %token PLUS "-"
      %token PLUS "*"
      %%
      start: PLUS "+" "-" "*";
    GRAMMAR
    grammar.prepare
    grammar.validate!
    states = Lrama::States.new(grammar, Lrama::Tracer.new(Lrama::Logger.new))
    states.compute
    context = Lrama::Context.new(states)

    plus, alias_plus, minus, star = grammar.rules.last.rhs
    expect(plus.alias_name).to eq('"+"')
    expect(plus.tag.s_value).to eq("<i>")
    expect(alias_plus).to be(plus)
    expect(minus).not_to be(plus)
    expect(minus.tag).to be_nil
    expect(minus.enum_name).to eq("YYSYMBOL_#{minus.number}_")
    expect(context.yytranslate[minus.token_id]).to eq(minus.number)
    expect(star).not_to be(minus)
    expect(star.tag).to be_nil
    expect(star.enum_name).to eq("YYSYMBOL_#{star.number}_")
    expect(context.yytranslate[star.token_id]).to eq(star.number)
    expect(context.yytokentype.map(&:first)).to eq(["YYEMPTY", "YYEOF", "YYerror", "YYUNDEF", "PLUS"])
  end

  it 'omits token names that are not C identifiers while preserving their translation' do
    grammar = Lrama::Parser.new(<<~'GRAMMAR', "token_names.y").parse
      %token my-tok 300 "hyphen" my_tok dot.tok .tok
      %%
      start: my-tok my_tok dot.tok .tok;
    GRAMMAR
    grammar.prepare
    grammar.validate!
    states = Lrama::States.new(grammar, Lrama::Tracer.new(Lrama::Logger.new))
    states.compute
    context = Lrama::Context.new(states)

    expect(context.yytokentype.map(&:first)).to eq(["YYEMPTY", "YYEOF", "YYerror", "YYUNDEF", "my_tok"])
    grammar.rules.last.rhs.each do |symbol|
      expect(context.yytranslate[symbol.token_id]).to eq(symbol.number)
    end
  end

  describe "basic" do
    it do
      path = "context/basic.y"
      y = File.read(fixture_path(path))
      grammar = Lrama::Parser.new(y, path).parse
      grammar.prepare
      grammar.validate!
      states = Lrama::States.new(grammar, Lrama::Tracer.new(Lrama::Logger.new))
      states.compute
      context = Lrama::Context.new(states)

      # These expectations are based on Bison 3.8.2.
      # generating file.
      expect(context.yytokentype).to eq([
        ["YYEMPTY",         -2, nil],
        ["EOI",              0, "\"EOI\""],
        ["YYerror",        256, "error"],
        ["YYUNDEF",        257, "\"invalid token\""],
        ["keyword_class",  258, "keyword_class"],
        ["keyword_class2", 259, "keyword_class2"],
        ["tNUMBER",        260, "tNUMBER"],
        ["tSTRING",        261, "tSTRING"],
        ["keyword_end",    262, "\"end\""],
        ["tPLUS",          263, "\"+\""],
        ["tMINUS",         264, "\"-\""],
        ["tEQ",            265, "\"=\""],
        ["tEQEQ",          266, "\"==\""],
      ])
      expect(context.yysymbol_kind_t).to eq([
        ["YYSYMBOL_YYEMPTY",                -2, nil],
        ["YYSYMBOL_YYEOF",                   0, "\"EOI\""],
        ["YYSYMBOL_YYerror",                 1, "error"],
        ["YYSYMBOL_YYUNDEF",                 2, "\"invalid token\""],
        ["YYSYMBOL_3_backslash_",            3, "\"backslash\""],
        ["YYSYMBOL_4_escaped_vertical_tab_", 4, "\"escaped vertical tab\""],
        ["YYSYMBOL_keyword_class",           5, "keyword_class"],
        ["YYSYMBOL_keyword_class2",          6, "keyword_class2"],
        ["YYSYMBOL_tNUMBER",                 7, "tNUMBER"],
        ["YYSYMBOL_tSTRING",                 8, "tSTRING"],
        ["YYSYMBOL_keyword_end",             9, "\"end\""],
        ["YYSYMBOL_tPLUS",                  10, "\"+\""],
        ["YYSYMBOL_tMINUS",                 11, "\"-\""],
        ["YYSYMBOL_tEQ",                    12, "\"=\""],
        ["YYSYMBOL_tEQEQ",                  13, "\"==\""],
        ["YYSYMBOL_14_",                    14, "'>'"],
        ["YYSYMBOL_15_",                    15, "'+'"],
        ["YYSYMBOL_16_",                    16, "'-'"],
        ["YYSYMBOL_17_",                    17, "'!'"],
        ["YYSYMBOL_YYACCEPT",               18, "$accept"],
        ["YYSYMBOL_program",                19, "program"],
        ["YYSYMBOL_class",                  20, "class"],
        ["YYSYMBOL_21_1",                   21, "$@1"],
        ["YYSYMBOL_strings_1",              22, "strings_1"],
        ["YYSYMBOL_strings_2",              23, "strings_2"],
        ["YYSYMBOL_string_1",               24, "string_1"],
        ["YYSYMBOL_string_2",               25, "string_2"],
        ["YYSYMBOL_string",                 26, "string"],
      ])
      expect(context.yyfinal).to eq(15)
      expect(context.yylast).to eq(11)
      expect(context.yyntokens).to eq(18)
      expect(context.yynnts).to eq(9)
      expect(context.yynrules).to eq(13)
      expect(context.yynstates).to eq(21)
      expect(context.yymaxutok).to eq(266)
      expect(context.yytranslate).to eq([
         0,     2,     2,     2,     2,     2,     2,     2,     2,     2,
         2,     4,     2,     2,     2,     2,     2,     2,     2,     2,
         2,     2,     2,     2,     2,     2,     2,     2,     2,     2,
         2,     2,     2,    17,     2,     2,     2,     2,     2,     2,
         2,     2,     2,    15,     2,    16,     2,     2,     2,     2,
         2,     2,     2,     2,     2,     2,     2,     2,     2,     2,
         2,     2,    14,     2,     2,     2,     2,     2,     2,     2,
         2,     2,     2,     2,     2,     2,     2,     2,     2,     2,
         2,     2,     2,     2,     2,     2,     2,     2,     2,     2,
         2,     2,     3,     2,     2,     2,     2,     2,     2,     2,
         2,     2,     2,     2,     2,     2,     2,     2,     2,     2,
         2,     2,     2,     2,     2,     2,     2,     2,     2,     2,
         2,     2,     2,     2,     2,     2,     2,     2,     2,     2,
         2,     2,     2,     2,     2,     2,     2,     2,     2,     2,
         2,     2,     2,     2,     2,     2,     2,     2,     2,     2,
         2,     2,     2,     2,     2,     2,     2,     2,     2,     2,
         2,     2,     2,     2,     2,     2,     2,     2,     2,     2,
         2,     2,     2,     2,     2,     2,     2,     2,     2,     2,
         2,     2,     2,     2,     2,     2,     2,     2,     2,     2,
         2,     2,     2,     2,     2,     2,     2,     2,     2,     2,
         2,     2,     2,     2,     2,     2,     2,     2,     2,     2,
         2,     2,     2,     2,     2,     2,     2,     2,     2,     2,
         2,     2,     2,     2,     2,     2,     2,     2,     2,     2,
         2,     2,     2,     2,     2,     2,     2,     2,     2,     2,
         2,     2,     2,     2,     2,     2,     2,     2,     2,     2,
         2,     2,     2,     2,     2,     2,     1,     2,     5,     6,
         7,     8,     9,    10,    11,    12,    13
      ])
      expect(context.yytname[context.yytranslate[11]]).to eq("\"escaped vertical tab\"")
      expect(context.yytname[context.yytranslate[258]]).to eq("keyword_class")
      expect(context.yyrline).to eq([
         0,    64,    64,    65,    66,    69,    71,    71,    74,    77,
        78,    81,    84,    87
      ])
      expect(context.yytname).to eq([
        "\"EOI\"", "error", "\"invalid token\"", "\"backslash\"",
        "\"escaped vertical tab\"", "keyword_class", "keyword_class2", "tNUMBER",
        "tSTRING", "\"end\"", "\"+\"", "\"-\"", "\"=\"", "\"==\"", "'>'", "'+'",
        "'-'", "'!'", "$accept", "program", "class", "$@1", "strings_1",
        "strings_2", "string_1", "string_2", "string"
      ])
      expect(context.yypact_ninf).to eq(-11)
      expect(context.yytable_ninf).to eq(-1)
      expect(context.yypact).to eq([
        -5,    -6,    -4,    -4,     3,   -11,    -8,   -11,   -11,   -11,
       -11,   -11,   -11,   -11,   -10,   -11,   -11,   -11,   -11,    -3,
       -11
      ])
      expect(context.yydefact).to eq([
         0,     0,     0,     0,     0,     2,     0,    13,     3,     8,
        11,     4,     9,    10,    11,     1,     5,     6,    12,     0,
         7
      ])
      expect(context.yypgoto).to eq([
       -11,   -11,   -11,   -11,   -11,   -11,     4,   -11,     5
      ])
      expect(context.yydefgoto).to eq([
         0,     4,     5,    19,     8,    11,     9,    13,    10
      ])
      expect(context.yytable).to eq([
         1,    16,     6,    15,     7,    18,    20,    12,    14,    17,
         2,     3
      ])
      expect(context.yycheck).to eq([
         5,     9,     8,     0,     8,    15,     9,     3,     3,    17,
        15,    16
      ])
      expect(context.yystos).to eq([
         0,     5,    15,    16,    19,    20,     8,     8,    22,    24,
        26,    23,    24,    25,    26,     0,     9,    17,    15,    21,
         9
      ])
      expect(context.yyr1).to eq([
         0,    18,    19,    19,    19,    20,    21,    20,    22,    23,
        23,    24,    25,    26
      ])
      expect(context.yyr2).to eq([
         0,     2,     1,     2,     2,     3,     0,     5,     1,     1,
         1,     1,     2,     1
      ])

      # The tables for the goto of a reduction repeat the tables above
      # by rule and by the default reduction rule of a state.
      lhs = context.yyr1.drop(1).map { |number| number - context.yyntokens }
      expect(context.yyrbase).to eq([0] + lhs.map { |index| context.yypgoto[index] })
      expect(context.yyrgoto).to eq([0] + lhs.map { |index| context.yydefgoto[index] })
      expect(context.yydlen).to eq(context.yydefact.map { |rule| context.yyr2[rule] })
      expect(context.yydbase).to eq(context.yydefact.map { |rule| context.yyrbase[rule] })
      expect(context.yydgoto).to eq(context.yydefact.map { |rule| context.yyrgoto[rule] })
    end
  end

  describe "compute_yydefact" do
    [:lalr, :ielr].each do |lr_type|
      it "omits #{lr_type} reductions already discarded by precedence" do
        source = "%define lr.type #{lr_type}\n" + File.read(fixture_path("ielr/selected_reduction_lookaheads.y"))
        grammar = Lrama::Parser.new(source, "precedence.y").parse
        grammar.prepare
        states = Lrama::States.new(grammar, Lrama::Tracer.new(Lrama::Logger.new))
        states.compute
        states.compute_ielr if lr_type == :ielr
        state = states.states.find { |s| s.reduces.length == 2 }
        empty = state.reduces.find { |reduce| reduce.rule.rhs.empty? }
        direct = state.reduces.find { |reduce| !reduce.rule.rhs.empty? }
        token = grammar.find_symbol_by_s_value!("'b'")

        expect(empty.look_ahead).to include(token)
        expect(empty.selected_look_ahead).not_to include(token)
        expect(empty.selected_look_ahead).to include(grammar.find_symbol_by_s_value!("'c'"))
        expect(direct.selected_look_ahead).to include(token)
        context = Lrama::Context.new(states)
        index = context.yypact[state.id] + token.number
        expect(context.yycheck[index]).to eq(token.number)
        expect(context.yytable[index]).to eq(-(direct.rule.id + 1))
      end

      ["empty: %empty;\ndirect: 'a';", "direct: 'a';\nempty: %empty;"].each do |rules|
        it "resolves #{lr_type} R/R conflicts by rule order with #{rules.lines.first.strip} first" do
          grammar = Lrama::Parser.new(<<~GRAMMAR, "reduce_order.y").parse
            %define lr.type #{lr_type}
            %%
            start: 'a' empty 'b' 'x' | direct 'b' 'y';
            #{rules}
          GRAMMAR
          grammar.prepare
          states = Lrama::States.new(grammar, Lrama::Tracer.new(Lrama::Logger.new))
          states.compute
          states.compute_ielr if lr_type == :ielr
          context = Lrama::Context.new(states)

          expect(states.rr_conflicts_count).to eq(1)
          state = states.states.find { |s| s.reduces.length == 2 }
          token = grammar.find_symbol_by_s_value!("'b'")
          index = context.yypact[state.id] + token.number
          expect(context.yycheck[index]).to eq(token.number)
          expect(context.yytable[index]).to eq(-(grammar.rules[3].id + 1))
        end
      end

      ["'a' | 'a'", "|"].each do |alternatives|
        it "builds #{lr_type} tables for duplicate alternatives #{alternatives.inspect}" do
          grammar = Lrama::Parser.new(<<~GRAMMAR, "duplicate.y").parse
            %define lr.type #{lr_type}
            %%
            start: item;
            item: #{alternatives};
          GRAMMAR
          grammar.prepare
          states = Lrama::States.new(grammar, Lrama::Tracer.new(Lrama::Logger.new))
          states.compute
          states.compute_ielr if lr_type == :ielr
          context = Lrama::Context.new(states)

          expect(states.rr_conflicts_count).to eq(1)
          state = states.states.find { |s| s.reduces.length == 2 }
          expect(state.reduces.map(&:look_ahead)).to eq([[grammar.eof_symbol], [grammar.eof_symbol]])
          action = context.yytable[context.yypact[state.id] + grammar.eof_symbol.number]
          expect(action).to eq(-(grammar.rules[-2].id + 1))

          states.compute_la_sources_for_conflicted_states
          sources = state.reduces.map { |reduce| reduce.look_ahead_sources.fetch(grammar.eof_symbol) }
          expect(sources.map(&:length)).to eq([1, 1])
        end
      end
    end

    describe "S/R conflicts are resolved to reduce" do
      it "does not include shift into actions" do
        y = <<~INPUT
          %{
          // Prologue
          %}

          %union {
            int i;
          }

          %token unary "+@"
          %token tNUMBER

          %left  '+' '-'
          %right unary

          %%

          program: expr ;

          expr: unary expr
              | expr '+' expr
              | expr '-' expr
              | arg
              ;

          arg: tNUMBER ;

          %%
        INPUT

        grammar = Lrama::Parser.new(y, "parse.y").parse
        grammar.prepare
        grammar.validate!
        states = Lrama::States.new(grammar, Lrama::Tracer.new(Lrama::Logger.new))
        states.compute
        context = Lrama::Context.new(states)

        expect(context.yypact).to eq([
          -2,    -2,    -3,     3,     0,    -3,    -3,    -3,    -2,    -2,
          -3,    -3
        ])
        expect(context.yypgoto).to eq([
          -3,    -3,    -1,    -3
        ])
        expect(context.yycheck).to eq([
          1,     3,     4,     0,    -1,     5,     6,     8,     9
        ])
        expect(context.yytable).to eq([
          6,     1,     2,     7,     0,     8,     9,    10,    11
        ])
      end
    end

    describe "R/R conflicts are resolved by look ahead tokens" do
      it "includes reduce into actions" do
        y = <<~INPUT
          %{
          // Prologue
          %}

          %union {
            int i;
          }

          %token tNUMBER

          %%

          program: stmt ;

          stmt: expr1 ';'
              | expr2 '.'
              ;

          expr1: tNUMBER ;

          expr2: tNUMBER ;

          %%
        INPUT

        grammar = Lrama::Parser.new(y, "parse.y").parse
        grammar.prepare
        grammar.validate!
        states = Lrama::States.new(grammar, Lrama::Tracer.new(Lrama::Logger.new))
        states.compute
        context = Lrama::Context.new(states)

        expect(context.yydefact).to eq([
          0,     5,     0,     2,     0,     0,     1,     3,     4
        ])
        expect(context.yydefgoto).to eq([
          0,     2,     3,     4,     5
        ])

        expect(context.yypact).to eq([
          -3,    -4,     2,    -5,    -1,     0,    -5,    -5,    -5
        ])
        expect(context.yypgoto).to eq([
          -5,    -5,    -5,    -5,    -5
        ])
        expect(context.yycheck).to eq([
          3,     5,     0,     4,    -1,     5
        ])
        expect(context.yytable).to eq([
          1,    -6,     6,     7,     0,     8
        ])
      end
    end
  end

  describe "%define lr.eliminate-unit-rules" do
    def build_context(define)
      y = <<~INPUT
        %union {
          int i;
        }

        %token <i> tNUMBER
        %type <i> program expr term factor

        #{define}

        %%

        program: expr ;

        expr: term
            | expr '+' term { $$ = $1 + $3; }
            ;

        term: factor
            | term '*' factor { $$ = $1 * $3; }
            ;

        factor: tNUMBER
              | '(' expr ')' { $$ = $2; }
              ;

        %%
      INPUT

      grammar = Lrama::Parser.new(y, "parse.y").parse
      grammar.prepare
      grammar.validate!
      states = Lrama::States.new(grammar, Lrama::Tracer.new(Lrama::Logger.new))
      states.compute
      Lrama::Context.new(states)
    end

    # The states entered by the transitions, by shifts and gotos.
    def destinations(context)
      (context.yytable.select(&:positive?) + context.yydefgoto).uniq
    end

    # The states whose only action is the reduction by a unit rule without
    # action: `factor: tNUMBER •` and `term: factor •`.
    def unit_rule_states(context)
      context.states.states.select do |state|
        state.term_transitions.empty? && state.nterm_transitions.empty? && state.reduces.count == 1 &&
          context.yyunit[state.default_reduction_rule.id + 1] == 1
      end.map(&:id)
    end

    it "marks unit rules without action in yyunit" do
      context = build_context("%define lr.eliminate-unit-rules")

      # $accept: program "end of file", program: expr, expr: term,
      # expr: expr '+' term, term: factor, term: term '*' factor,
      # factor: tNUMBER, factor: '(' expr ')'
      expect(context.yyunit).to eq([0, 0, 1, 1, 0, 1, 0, 1, 0])
    end

    it "does not enter the states which only reduce by a unit rule without action" do
      context = build_context("%define lr.eliminate-unit-rules")

      expect(unit_rule_states(context)).to eq([1, 6])
      expect(destinations(context) & [1, 6]).to eq([])
    end

    it "enters the states which have other actions" do
      context = build_context("%define lr.eliminate-unit-rules")

      # `expr: term •` and `term: term • '*' factor`
      expect(destinations(context)).to include(5)
    end

    it "enters all the states without the definition" do
      context = build_context("")

      expect(destinations(context) & [1, 6]).to contain_exactly(1, 6)
    end
  end
end
