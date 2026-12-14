# frozen_string_literal: true

require "open3"
require "tmpdir"

RSpec.describe "LAC runtime" do
  def with_lac_parser(source, instrument: false, flags: [], lac: "full", diagnostics: false)
    Dir.mktmpdir("lrama-lac") do |dir|
      compiler = ENV.fetch("COMPILER", "cc")
      cpp = compiler.include?("++")
      grammar = File.join(dir, "parser.y")
      output = File.join(dir, cpp ? "parser.cpp" : "parser.c")
      executable = File.join(dir, "parser")
      File.write(grammar, <<~GRAMMAR + source)
        %define parse.lac #{lac}
        %code provides {
          #include <stdio.h>
          static int yyerror(YYLTYPE *loc, const char *message)
          { (void)loc; #{diagnostics ? "puts(message)" : "(void)message"}; return 0; }
        }
      GRAMMAR
      Lrama::Command.new(["-o", output, grammar]).run
      if instrument
        code = File.read(output)
        expect(code.sub!(/(yy_static_decide \([^)]+\)\n\{)/, "\\1\n  if (token == YYSYMBOL_YYEOF) eof_checks++;")).not_to be_nil
        File.write(output, code)
      end
      _out, err, status = Open3.capture3(compiler, cpp ? "-std=c++11" : "-std=c99", "-Werror", *flags, output, "-o", executable)
      expect(status.success?).to be(true), err
      yield executable
    end
  end

  it "updates the scanner and lookahead context when a unit rule replaces the top state" do
    with_lac_parser(<<~'GRAMMAR') do |parser|
      %define lr.type pslr
      %define api.pslr.lexer generated
      %define lr.eliminate-unit-rules
      %%
      start: a 'b' 'c';
      a: 'x' | 'x' 'j';
      %%
      int main(void) {
        yypslr_set_input("xbc", 3);
        return yyparse();
      }
    GRAMMAR
      _out, err, status = Open3.capture3(parser)
      expect(status).to be_success, err
    end
  end

  it "checks empty reductions and depth limits without a context table" do
    stub_const("Lrama::StaticLookahead::PRODUCT_CELLS", 0)
    with_lac_parser(<<~'GRAMMAR', flags: ["-DYYMAXDEPTH=4"]) do |parser|
      %define lr.type pslr
      %define api.pslr.lexer generated
      %token-pattern A /a/
      %%
      start: n n n A;
      n: %empty;
      %%
      int main(void) {
        yy_state_t stack[] = {0, 0};
        if (yy_static_decide(stack, stack, YYSYMBOL_A, NULL) != 1) return 1;
        return yy_static_decide(stack, stack + 1, YYSYMBOL_A, NULL) != YYENOMEM;
      }
    GRAMMAR
      _out, err, status = Open3.capture3(parser)
      expect(status).to be_success, err
    end
  end

  %w[ielr canonical-lr].each do |tables|
    %w[full none].each do |lac|
      it "checks the actions after right recursion with #{tables}, LAC #{lac}" do
        with_lac_parser(<<~GRAMMAR, diagnostics: true, lac: lac, flags: ["-DYY_STATIC_CACHE=2"]) do |parser|
          %define lr.type pslr
          %define api.pslr.lexer generated
          %define pslr.tables #{tables}
          %nonassoc 't'
          %%
          s: 'p' n 't' | 'q' n 't' | f 't' | f 'u' | 'q' n 'u';
          f: 'p' n %prec 't';
          n: 'z' n | 'x' { printf("R "); } | 'x' 'j';
          %%
          int main(int argc, char **argv) {
            for (int i = 1; i < argc; ++i) {
              yypslr_set_input(argv[i], strlen(argv[i]));
              printf("%d\\n", yyparse());
            }
            return 0;
          }
        GRAMMAR
          inputs = [0, 2, 512].flat_map { |n| %w[p q].map { |prefix| "#{prefix}#{'z' * n}xt" } }
          out, err, status = Open3.capture3(parser, *inputs)
          expect(status).to be_success, err
          if lac == "none"
            expect(out.lines.grep(/\AR syntax error/).size).to eq(3)
          else
            expect(out).to eq("syntax error, unexpected 't', expecting 'u' or 'j'\n1\nR 0\n" * 3)
          end
        end
      end
    end
  end

  it "does not copy the parser stack or repeatedly validate unchanged lookahead" do
    with_lac_parser(<<~'GRAMMAR', instrument: true) do |parser|
      %code provides {
        #include <stdlib.h>
        #include <string.h>
        #include <stdio.h>
        #define YYINITDEPTH 2048
        static long copied_states = 0, allocations = 0, eof_checks = 0;
        #define YYCOPY(Dst, Src, Count) (copied_states += (Count), memcpy((Dst), (Src), (Count) * sizeof(*(Src))))
        #define YYMALLOC(Size) (allocations++, malloc(Size))
        static int remaining;
      }
      %token A
      %code provides {
        static int yylex(YYSTYPE *value)
        { (void)value; return remaining-- > 0 ? A : YYEOF; }
      }
      %%
      start: list;
      list: %empty | A list;
      %%
      int main(void) {
        int lengths[] = {256, 1024};
        int i;
        for (i = 0; i < 2; i++) {
          copied_states = allocations = eof_checks = 0;
          remaining = lengths[i];
          if (yyparse()) return 1;
          printf("%ld %ld %ld\n", copied_states, allocations, eof_checks);
        }
        return 0;
      }
    GRAMMAR
      out, err, status = Open3.capture3(parser)
      expect(status.success?).to be(true), err
      expect(out).to eq("0 0 1\n0 0 1\n")
    end
  end

  it "runs a default reduction before asking the lexer for the next token" do
    with_lac_parser(<<~'GRAMMAR') do |parser|
      %token A B BAD
      %code provides {
        static int enabled;
        static int yylex(YYSTYPE *value) {
          static int reads;
          (void)value;
          switch (reads++) {
            case 0: return A;
            case 1: return enabled ? B : BAD;
            default: return YYEOF;
          }
        }
      }
      %%
      start: prefix B;
      prefix: A { enabled = 1; };
      %%
      int main(void) { return yyparse(); }
    GRAMMAR
      _out, err, status = Open3.capture3(parser)
      expect(status.success?).to be(true), err
    end
  end

  it "retains scanner rows when a later action clears unchecked lookahead" do
    with_lac_parser(<<~GRAMMAR, lac: "none") do |parser|
      %define lr.type pslr
      %define api.pslr.lexer generated
      %token-pattern X /x/
      %token-pattern T /t/
      %token-pattern B /a/
      %token-pattern A /a/
      %token-pattern U /u/
      %right T
      %%
      start: short clear T A | short U | X T;
      short: X %prec T;
      clear: %empty { yyclearin; };
      %%
      int main(void) {
        yypslr_set_input("x?ta", 4);
        return yyparse();
      }
    GRAMMAR
      _out, err, status = Open3.capture3(parser)
      expect(status.success?).to be(true), err
    end
  end

  it "revalidates lookahead changed by a semantic action before further reductions" do
    with_lac_parser(<<~'GRAMMAR') do |parser|
      %code provides { static int reduced = 0; }
      %token A B C
      %code provides {
        static int yylex(YYSTYPE *value) {
          static int tokens[] = {A, B, YYEOF};
          static int i = 0;
          (void)value;
          return tokens[i++];
        }
      }
      %%
      start: mid B;
      mid: prefix { reduced++; };
      prefix: A { yychar = C; };
      %%
      int main(void) { return yyparse() == 1 && reduced == 0 ? 0 : 1; }
    GRAMMAR
      _out, err, status = Open3.capture3(parser)
      expect(status.success?).to be(true), err
    end
  end

  it "revalidates a new lookahead after yyclearin even when its token kind is unchanged" do
    with_lac_parser(<<~'GRAMMAR', instrument: true) do |parser|
      %code provides { static int eof_checks = 0; }
      %token A B
      %code provides {
        static int yylex(YYSTYPE *value) {
          static int i = 0;
          (void)value;
          return i++ ? YYEOF : A;
        }
      }
      %%
      start: n;
      n: A { yyclearin; } | A B;
      %%
      int main(void) { return yyparse() || eof_checks != 2; }
    GRAMMAR
      _out, err, status = Open3.capture3(parser)
      expect(status.success?).to be(true), err
    end
  end

  it "revalidates YYBACKUP after it changes the stack while keeping the same lookahead kind" do
    with_lac_parser(<<~'GRAMMAR', instrument: true) do |parser|
      %code provides { static int eof_checks = 0, backed_up = 0, reduced = 0; }
      %token A B
      %code provides {
        static int yylex(YYSTYPE *value) {
          static int i = 0;
          (void)value;
          return i++ ? YYEOF : A;
        }
      }
      %%
      start: n;
      n: A {
        if (!backed_up) {
          backed_up = 1;
          yyclearin;
          YYBACKUP(YYEOF, 0);
        }
        reduced++;
      }
      | A B
      | %empty { reduced++; };
      %%
      int main(void) { return yyparse() || !backed_up || reduced != 1 || eof_checks != 2; }
    GRAMMAR
      _out, err, status = Open3.capture3(parser)
      expect(status.success?).to be(true), err
    end
  end

  it "preserves allocation failures without copying states or running actions" do
    with_lac_parser(<<~'GRAMMAR', flags: ["-DYYINITDEPTH=2"]) do |parser|
      %code provides {
        #include <stdlib.h>
        #include <string.h>
        static int allocations = 0, releases = 0, copies = 0, fail = 0, reduced = 0;
        #define YYMALLOC(Size) (fail ? 0 : (allocations++, malloc(Size)))
        #define YYFREE(Ptr) (releases++, free(Ptr))
        #define YYCOPY(Dst, Src, Count) (copies++, memcpy((Dst), (Src), (Count) * sizeof(*(Src))))
      }
      %token A
      %code provides {
        static int yylex(YYSTYPE *value) {
          static int i = 0;
          (void)value;
          return i++ ? YYEOF : A;
        }
      }
      %%
      start: n n n n n A;
      n: %empty { reduced++; };
      %%
      int main(void) {
        yy_state_t stack[] = {0};
        if (yy_static_decide(stack, stack, YYSYMBOL_A, NULL) != 1) return 1;
        if (!allocations || copies || allocations != releases || stack[0] || reduced) return 2;
        fail = 1;
        if (yy_static_decide(stack, stack, YYSYMBOL_A, NULL) != YYENOMEM) return 3;
        if (stack[0] || reduced) return 4;
        fail = 0;
        if (yyparse() || reduced != 5) return 5;
        return 0;
      }
    GRAMMAR
      _out, err, status = Open3.capture3(parser)
      expect(status.success?).to be(true), err
    end
  end

  it "reports a plain syntax error if lookahead runs out of memory while retrying a long diagnostic" do
    with_lac_parser(<<~GRAMMAR, diagnostics: true) do |parser|
      %code provides {
        #include <stdlib.h>
        #define YYINITDEPTH 2
        static void *allocate(size_t size) {
          static int allocated_message;
          if (allocated_message) return NULL;
          if (size > 128) allocated_message = 1;
          return calloc(1, size);
        }
        #define YYMALLOC allocate
        static int yylex(YYSTYPE *value) { (void)value; return 'x'; }
      }
      %token LONG "#{'a' * 140}"
      %%
      s: n n n LONG | 'b';
      n: %empty;
      %%
      int main(void) { return yyparse(); }
    GRAMMAR
      out, _err, status = Open3.capture3(parser)
      expect(status.exitstatus).to eq(2)
      expect(out.lines.map(&:chomp)).to eq(["syntax error", "memory exhausted"])
    end
  end

  it "respects YYMAXDEPTH across empty reductions" do
    with_lac_parser(<<~'GRAMMAR', flags: ["-DYYMAXDEPTH=4"]) do |parser|
      %token A
      %code provides {
        static int yylex(YYSTYPE *value) { (void)value; return YYEOF; }
      }
      %%
      start: n n n n n A;
      n: %empty;
      %%
      int main(void) {
        yy_state_t stack[] = {0};
        return yy_static_decide(stack, stack, YYSYMBOL_A, NULL) == YYENOMEM && stack[0] == 0 ? 0 : 1;
      }
    GRAMMAR
      _out, err, status = Open3.capture3(parser)
      expect(status.success?).to be(true), err
    end
  end
end
