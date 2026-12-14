# frozen_string_literal: true

require_relative "../support/compiled_parser"

RSpec.describe "generated runtime" do
  include CompiledParser

  def with_parser(source, flags: [], &block)
    with_compiled_parser(<<~GRAMMAR + source, flags: flags, &block)
      %code provides {
        static int yyerror(YYLTYPE *loc, const char *message)
        {
          (void)loc;
          (void)message;
          return 0;
        }
      }
    GRAMMAR
  end

  %w[ielr pslr].each do |type|
    lexer = type == "pslr" ? "%define api.pslr.lexer generated" : <<~GRAMMAR
      %code provides {
        static const char *input;
        static int yylex(YYSTYPE *value) { (void)value; return *input ? *input++ : YYEOF; }
      }
    GRAMMAR

    [
      ["an explicit nonassociative error", { "pxa" => nil, "qxa" => "r", "qxb" => "l" }, <<~GRAMMAR],
        %expect 0
        %nonassoc 'a'
        %precedence HIGH
        %%
        start: 'p' l 'a' | 'q' l 'b' | 'p' r 'a' | 'q' r 'a';
        l: 'x' %prec 'a' { putchar('l'); };
        r: 'x' %prec HIGH { putchar('r'); } | 'x' 'a';
      GRAMMAR
      ["an unconditional empty reduction", { "pxa" => "l", "qxa" => "or", "qxb" => "l" }, <<~GRAMMAR],
        %%
        start: 'p' l 'a' | 'q' l 'b' | 'p' r | 'q' r;
        l: 'x' { putchar('l'); };
        r: 'x' opt 'a' { putchar('r'); };
        opt: %empty { putchar('o'); };
      GRAMMAR
    ].each do |label, inputs, grammar|
      it "preserves the context of #{label} in #{type}" do
        with_parser(<<~GRAMMAR) do |parser|
          %define lr.type #{type}
          %code provides { #include <stdio.h> }
          #{lexer}
          #{grammar}
          %%
          int main(int argc, char **argv) {
            if (argc != 2) return 2;
            #{type == "pslr" ? 'yypslr_set_input(argv[1], 3);' : 'input = argv[1];'}
            return yyparse();
          }
        GRAMMAR
          inputs.each do |input, reductions|
            out, err, status = Open3.capture3(parser, input)
            aggregate_failures(input) do
              expect(status.exitstatus).to eq(reductions ? 0 : 1)
              expect(out).to eq(reductions.to_s)
              expect(err).to be_empty
            end
          end
        end
      end
    end
  end

  %w[ielr canonical-lr].each do |tables|
    %w[full none].each do |lac|
      it "scans before a conflict-resolved reduction with #{tables} tables and LAC #{lac}" do
        with_parser(<<~GRAMMAR) do |parser|
          %define lr.type pslr
          %define pslr.tables #{tables}
          %define parse.lac #{lac}
          %define api.pslr.lexer generated
          %expect 0
          %code provides { #include <stdio.h> }
          %token-pattern A /a/ B /b/ T /b/
          %token-action B { putchar('B'); }
          %token-action T { putchar('T'); }
          %lex-no-tie B T
          %lex-prec B <- T
          %precedence A
          %nonassoc T
          %precedence B
          %%
          s: f T | A n T | A n B | A m T | A z | B n T | B m A | B z;
          m: A;
          n: A %prec B;
          z: A T;
          f: A n %prec T;
          %%
          int main(int argc, char **argv) {
            if (argc != 2) return 2;
            yypslr_set_input(argv[1], 3);
            return yyparse();
          }
        GRAMMAR
          { "aab" => [1, "T"], "bab" => [0, "BT"], "baa" => [0, "B"] }.each do |input, expected|
            out, err, status = Open3.capture3(parser, input)
            expect([status.exitstatus, out]).to eq(expected), "#{input}: #{err}"
          end
        end
      end
    end

    it "selects the end token after a nonassociative expression with #{tables} tables" do
      with_parser(<<~GRAMMAR) do |parser|
        %define lr.type pslr
        %define pslr.tables #{tables}
        %define api.pslr.lexer generated
        %token-pattern A /a/
        %token-pattern OP /o/
        %token-pattern END /o/
        %lex-prec END <- OP
        %nonassoc OP
        %%
        start: expr END;
        expr: A | expr OP expr;
        %%
        int main(void) { yypslr_set_input("aoao", 4); return yyparse(); }
      GRAMMAR
        _out, err, status = Open3.capture3(parser)
        expect(status.exitstatus).to eq(0), err
      end
    end
  end

  it "compiles PSLR scanning without user-provided string declarations or layout tokens" do
    with_parser(<<~GRAMMAR) do |parser|
      %define lr.type pslr
      %define api.pslr.lexer generated
      %token-pattern A /a/
      %%
      start: A;
      %%
      int main(void) { yypslr_set_input("a", 1); return yyparse(); }
    GRAMMAR
      _out, err, status = Open3.capture3(parser)
      expect(status.success?).to be(true), err
    end
  end

  it "preserves the outer scanner across nested parses from token and grammar actions" do
    with_parser(<<~'GRAMMAR') do |parser|
      %define lr.type pslr
      %define api.pslr.lexer generated
      %define api.pure full
      %locations
      %code provides {
        #include <stdlib.h>
        #define YYPSLR_LAYOUT_BUFFER_SIZE 2
      }
      %token-pattern A /a/
      %token-pattern B /b/
      %token-pattern YYLAYOUT_WS /[ \n]+/
      %token-action A {
        int length = YYPSLR_LAYOUT_LENGTH;
        const char *layout = length == 2 ? "  " : "\n  ";
        yypslr_set_input("   b", 4);
        if (yyparse() || YYPSLR_LAYOUT_LENGTH != length
            || strcmp(YYPSLR_LAYOUT_TEXT, layout)) exit(2);
      }
      %%
      start: prefix A {
        if (@2.first_line != 2 || @2.first_column != 3 || @2.last_column != 4) YYABORT;
      } | B;
      prefix: A {
        yypslr_set_input("b", 1);
        if (yyparse() || @1.first_line != 1 || @1.first_column != 3) YYABORT;
      };
      %%
      int main(void) {
        YYSTYPE value;
        YYLTYPE loc;
        yypslr_set_input("  a\n  a", 7);
        if (yyparse()) return 3;
        yypslr_set_input("  a", 3);
        if (yylex(&value, &loc) != A || loc.first_column != 3 || loc.last_column != 4) return 4;
        return yylex(&value, &loc) != YYEOF;
      }
    GRAMMAR
      _out, err, status = Open3.capture3(parser)
      expect(status.success?).to be(true), "exit #{status.exitstatus}: #{err}"
    end
  end

  it "keeps scanner state independent while two threads are inside yyparse" do
    skip "requires pthreads" if windows?
    with_parser(<<~GRAMMAR, flags: ["-pthread"]) do |parser|
      %define lr.type pslr
      %define api.pslr.lexer generated
      %define api.pure full
      %parse-param {int expected}
      %code provides {
        #include <pthread.h>
        #define yyerror(Loc, Expected, Message) yyerror(Loc, Message)
        static pthread_t thread;
        static pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;
        static pthread_cond_t changed = PTHREAD_COND_INITIALIZER;
        static int phase;
        static void enter_phase(int next_phase) {
          pthread_mutex_lock(&mutex);
          while (phase < next_phase - 1) pthread_cond_wait(&changed, &mutex);
          phase = next_phase;
          pthread_cond_broadcast(&changed);
          pthread_mutex_unlock(&mutex);
        }
      }
      %initial-action {
        if (expected == B) {
          enter_phase(1);
          enter_phase(4);
        } else {
          enter_phase(3);
          if (pthread_join(thread, 0)) YYABORT;
        }
      }
      %token-pattern A /a/
      %token-pattern B /b/
      %%
      start: A { if (expected != A) YYABORT; } | B { if (expected != B) YYABORT; };
      %%
      static void *worker(void *result) {
        yypslr_set_input("b", 1);
        *(int *)result = yyparse(B);
        return 0;
      }
      int main(void) {
        int result;
        yypslr_set_input("a", 1);
        if (pthread_create(&thread, 0, worker, &result)) return 1;
        enter_phase(2);
        return yyparse(A) || result;
      }
    GRAMMAR
      _out, err, status = Open3.capture3(parser)
      expect(status.success?).to be(true), "exit #{status.exitstatus}: #{err}"
    end
  end

  it "allows an initial action to set the generated lexer's input" do
    with_parser(<<~GRAMMAR) do |parser|
      %define lr.type pslr
      %define api.pslr.lexer generated
      %initial-action { yypslr_set_input("a", 1); }
      %token-pattern A /a/
      %%
      start: A;
      %%
      int main(void) { return yyparse(); }
    GRAMMAR
      _out, err, status = Open3.capture3(parser)
      expect(status.success?).to be(true), err
    end
  end

  ["lalr", "pslr"].each do |type|
    it "uses heap storage for LAC with #{type} and an alloca parser stack" do
      lexer = type == "pslr" ? "%define api.pslr.lexer generated" : <<~GRAMMAR
        %code provides {
          static int yylex(YYSTYPE *value)
          {
            static int read = 0;
            (void)value;
            return read++ ? YYEOF : A;
          }
        }
      GRAMMAR
      with_parser(<<~GRAMMAR, flags: ["-DYYSTACK_USE_ALLOCA=1"]) do |parser|
        %code provides { #include <string.h> }
        %define lr.type #{type}
        %define parse.lac full
        #{lexer}
        %token-pattern A /a/
        %%
        start: A;
        %%
        int main(void) {
          #{type == "pslr" ? 'yypslr_set_input("a", 1);' : ""}
          return yyparse();
        }
      GRAMMAR
        _out, err, status = Open3.capture3(parser)
        expect(status.success?).to be(true), err
      end
    end

    [false, true].each do |custom_copy|
      it "supports yyoverflow with #{type} LAC#{custom_copy ? ' and a custom YYCOPY' : ''}" do
        lexer = type == "pslr" ? "%define api.pslr.lexer generated" : <<~GRAMMAR
          %define parse.lac full
          %code provides {
            static int yylex(YYSTYPE *value)
            {
              static int read = 0;
              (void)value;
              return read++ ? YYEOF : A;
            }
          }
        GRAMMAR
        copy = custom_copy ? <<~GRAMMAR : ""
          #include <string.h>
          static int copy_count = 0;
          #define YYCOPY(Dst, Src, Count) (copy_count++, memcpy((Dst), (Src), (Count) * sizeof(*(Src))))
        GRAMMAR
        with_parser(<<~GRAMMAR) do |parser|
          %code provides {
            #define yyoverflow(Message, States, StatesSize, Values, ValuesSize, Locations, LocationsSize, StackSize) ((void)0)
            #{copy}
          }
          %define lr.type #{type}
          #{lexer}
          %token-pattern A /a/
          %%
          start: A;
          %%
          int main(void) {
            #{type == "pslr" ? 'yypslr_set_input("a", 1);' : ""}
            if (yyparse()) return 1;
            return #{custom_copy ? 'copy_count != 0' : '0'};
          }
        GRAMMAR
          _out, err, status = Open3.capture3(parser)
          expect(status.success?).to be(true), err
        end
      end
    end
  end

  it "tracks token, layout and EOF locations and resets them when input is replaced" do
    with_parser(<<~'GRAMMAR') do |parser|
      %code provides {
        #include <stdio.h>
        #include <string.h>
      }
      %define lr.type pslr
      %define api.pslr.lexer generated
      %locations
      %token-pattern A /a+/
      %token-pattern YYLAYOUT_WS /[ \t\r\n]+/
      %%
      start: A A {
        printf("%d:%d-%d:%d %d:%d-%d:%d\n",
               @1.first_line, @1.first_column, @1.last_line, @1.last_column,
               @2.first_line, @2.first_column, @2.last_line, @2.last_column);
      };
      %%
      int main(void) {
        YYSTYPE value = 0;
        YYLTYPE location;
        yypslr_set_input(" \naa\n a \n", 9);
        if (yyparse()) return 1;
        if (yylex(&value, &location) != YYEOF) return 2;
        printf("EOF %d:%d-%d:%d\n", location.first_line, location.first_column,
               location.last_line, location.last_column);
        yypslr_set_input("a aa", 4);
        return yyparse();
      }
    GRAMMAR
      out, err, status = Open3.capture3(parser)
      expect(status.success?).to be(true), err
      expect(out).to eq("2:1-2:3 3:2-3:3\nEOF 4:1-4:1\n1:1-1:2 1:3-1:5\n")
    end
  end

  it "sets custom token and EOF locations in the generated lexer" do
    with_parser(<<~'GRAMMAR', flags: ["-Wunused-but-set-variable"]) do |parser|
      %define lr.type pslr
      %define api.pslr.lexer generated
      %locations
      %code requires {
        struct Location {
          int line, column;
        #ifdef __cplusplus
          explicit Location() : line(0), column(0) {}
        #endif
        };
        #define YYLTYPE struct Location
        #define YYLLOC_DEFAULT(Current, Rhs, N) ((Current) = (Rhs)[N])
        #define YYPSLR_SET_LOCATION(Loc, FL, FC, LL, LC) \
          do { (Loc).line = (LL); (Loc).column = (LC); } while (0)
      }
      %token-pattern A /aa\nb/
      %token-pattern YYLAYOUT_WS /[ \n]+/
      %%
      start: A {
        if (@1.line != 3 || @1.column != 2) YYABORT;
      };
      %%
      int main(void) {
        YYSTYPE value = 0;
        YYLTYPE loc;
        yypslr_set_input("\n aa\nb ", 7);
        if (yyparse() || yylex(&value, &loc) != YYEOF) return 1;
        return loc.line != 3 || loc.column != 3;
      }
    GRAMMAR
      _out, err, status = Open3.capture3(parser)
      expect(status.success?).to be(true), err
    end
  end

  it "preserves the ninth and sixty-fourth lexer context flags" do
    declarations = (0...64).map { |i| "%lexer-context C#{i} A" }.join("\n")
    with_parser(<<~GRAMMAR) do |parser|
      %code provides { #include <string.h> }
      %define lr.type pslr
      %define api.pslr.lexer generated
      %token-pattern A /a/
      #{declarations}
      %%
      start: A;
      %%
      int main(void) {
        int state;
        int found = 0;
        for (state = 0; state < YYNSTATES; state++) {
          if (yy_lexer_context_is(state, YY_CTX_C8) && yy_lexer_context_is(state, YY_CTX_C63))
            found = 1;
        }
        if (!found || yy_lexer_context_is(-1, YY_CTX_C63)
            || yy_lexer_context_is(YYNSTATES, YY_CTX_C63)) return 1;
        yypslr_set_input("a", 1);
        return yyparse();
      }
    GRAMMAR
      _out, err, status = Open3.capture3(parser)
      expect(status.success?).to be(true), err
    end
  end

  it "clears layout text for adjacent tokens and EOF and after replacing input" do
    with_parser(<<~'GRAMMAR') do |parser|
      %code provides { #include <stdio.h> }
      %define lr.type pslr
      %define api.pslr.lexer generated
      %token-pattern A /a/
      %token-pattern B /b/
      %token-pattern YYLAYOUT_WS / +/
      %token-action A { printf("A %d:[%s]\n", YYPSLR_LAYOUT_LENGTH, YYPSLR_LAYOUT_TEXT); }
      %token-action B { printf("B %d:[%s]\n", YYPSLR_LAYOUT_LENGTH, YYPSLR_LAYOUT_TEXT); }
      %token-action YYEOF { printf("EOF %d:[%s]\n", YYPSLR_LAYOUT_LENGTH, YYPSLR_LAYOUT_TEXT); }
      %%
      start: A B;
      %%
      int main(void) {
        yypslr_set_input(" ab", 3);
        if (yyparse()) return 1;
        yypslr_set_input("a b ", 4);
        return yyparse();
      }
    GRAMMAR
      out, err, status = Open3.capture3(parser)
      expect(status.success?).to be(true), err
      expect(out).to eq("A 1:[ ]\nB 0:[]\nEOF 0:[]\nA 0:[]\nB 1:[ ]\nEOF 1:[ ]\n")
    end
  end

  it "generates an EOF lexer with locations for an empty token universe and consumes unexpected bytes" do
    with_parser(<<~GRAMMAR) do |parser|
      %define lr.type pslr
      %define api.pslr.lexer generated
      %locations
      %%
      start: %empty;
      %%
      int main(void) {
        YYSTYPE value = 0;
        YYLTYPE location;
        yypslr_set_input("", 0);
        if (yyparse()) return 1;
        yypslr_set_input("x", 1);
        if (!yyparse()) return 2;
        yypslr_set_input("x", 1);
        if (yylex(&value, &location) != YYUNDEF) return 3;
        if (location.first_column != 1 || location.last_column != 2) return 4;
        if (yylex(&value, &location) != YYEOF) return 5;
        if (location.first_column != 2 || location.last_column != 2) return 6;
        yypslr_set_input("", 0);
        return yyparse();
      }
    GRAMMAR
      _out, err, status = Open3.capture3(parser)
      expect(status.success?).to be(true), err
    end
  end

  [false, true].each do |scanner|
    it "runs the EOF action for an empty input pointer #{scanner ? 'with' : 'without'} scanner tables" do
      with_parser(<<~GRAMMAR) do |parser|
        %code provides { static int eof_count = 0; }
        %define lr.type pslr
        %define api.pslr.lexer generated
        #{'%token-pattern A /a/' if scanner}
        %token-action YYEOF { eof_count++; }
        %%
        start: %empty;
        %%
        int main(void) {
        #ifdef YYPSLR_ENABLED
          yypslr_scan_result result;
          if (yy_pseudo_scan_result(0, 0, 1, &result) != YYEMPTY
              || yy_pseudo_scan_result(-1, 0, 0, &result) != YYEMPTY) return 2;
        #endif
          yypslr_set_input(0, 0);
          if (yyparse() || eof_count != 1) return 1;
          yypslr_set_input("", 0);
          return yyparse() || eof_count != 2;
        }
      GRAMMAR
        _out, err, status = Open3.capture3(parser)
        expect(status.success?).to be(true), err
      end
    end

    it "uses a renamed EOF token and its action #{scanner ? 'with scanner and layout' : 'without token patterns'}" do
      patterns = scanner ? "%token-pattern A /a/\n%token-pattern YYLAYOUT_WS / +/" : ""
      with_parser(<<~GRAMMAR) do |parser|
        %code provides { static int eof_count = 0; static int trailing_layout = 0; }
        %define lr.type pslr
        %define api.pslr.lexer generated
        %token EOI 0
        %token-action EOI { eof_count++; trailing_layout = YYPSLR_LAYOUT_LENGTH; }
        #{patterns}
        %%
        start: #{scanner ? 'A' : '%empty'};
        %%
        int main(void) {
          yypslr_set_input("#{scanner ? 'a  ' : ''}", #{scanner ? 3 : 0});
          return yyparse() || eof_count != 1 || trailing_layout != #{scanner ? 2 : 0};
        }
      GRAMMAR
        _out, err, status = Open3.capture3(parser)
        expect(status.success?).to be(true), err
      end
    end
  end

  it "skips a precedence-only literal but scans one named in a lexical declaration" do
    with_parser(<<~GRAMMAR) do |parser|
      %define lr.type pslr
      %define api.pslr.lexer generated
      %token-pattern ID /[a-z]+/
      %left 'i' 'j'
      %lex-tie yyall yyall
      %lex-prec ID <~ 'j'
      %%
      start: ID %prec 'i';
      %%
      int main(void) {
        yypslr_set_input("i", 1);
        if (yyparse()) return 1;
        yypslr_set_input("j", 1);
        return yyparse() == 0;
      }
    GRAMMAR
      _out, err, status = Open3.capture3(parser)
      expect(status.success?).to be(true), err
    end
  end

  it "consumes an explicit end marker before parsing the next record" do
    with_parser(<<~'GRAMMAR') do |parser|
      %define lr.type pslr
      %define api.pslr.lexer generated
      %code provides {
        #include <stdlib.h>
      }
      %token END 0
      %token-pattern END /;/
      %token-pattern A /a/
      %token-action END { if (yyleng != 1) exit(3); }
      %%
      start: A;
      %%
      int main(void) {
        yypslr_set_input("a;a;", 4);
        return yyparse() || yyparse();
      }
    GRAMMAR
      _out, err, status = Open3.capture3(parser)
      expect(status.success?).to be(true), "exit #{status.exitstatus}: #{err}"
    end
  end
end
