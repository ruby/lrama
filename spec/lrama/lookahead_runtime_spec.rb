# frozen_string_literal: true

require "open3"
require "tmpdir"

RSpec.describe "reductions and lookahead at run time" do
  def with_parser(source, diagnostics: false)
    Dir.mktmpdir("lrama-lookahead") do |dir|
      compiler = ENV.fetch("COMPILER", "cc")
      cpp = compiler.include?("++")
      grammar = File.join(dir, "parser.y")
      output = File.join(dir, cpp ? "parser.cpp" : "parser.c")
      executable = File.join(dir, "parser")
      File.write(grammar, <<~GRAMMAR + source)
        %code provides {
          #include <stdio.h>
          static int yyerror(YYLTYPE *loc, const char *message)
          { (void)loc; #{diagnostics ? "puts(message)" : "(void)message"}; return 0; }
        }
      GRAMMAR
      Lrama::Command.new(["-o", output, grammar]).run
      _out, err, status = Open3.capture3(compiler, cpp ? "-std=c++11" : "-std=c99", "-Werror", output, "-o", executable)
      expect(status.success?).to be(true), err
      yield executable
    end
  end

  it "updates the scanner context when a unit rule replaces the top state" do
    with_parser(<<~'GRAMMAR') do |parser|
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

  # Only an exploratory parse could detect these errors before the action runs.
  %w[ielr canonical-lr].each do |tables|
    it "reports an error of %nonassoc after a reduction with #{tables} tables" do
      with_parser(<<~GRAMMAR, diagnostics: true) do |parser|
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
        expect(out).to eq("R syntax error, unexpected 't', expecting 'u'\n1\nR 0\n" * 3)
      end
    end
  end

  it "runs no action of a PSLR parser on a token which its state rejects" do
    with_parser(<<~'GRAMMAR', diagnostics: true) do |parser|
      %define lr.type pslr
      %define api.pslr.lexer generated
      %%
      start: item 'b' | 'q' item 'c';
      item: 'x' { printf("R "); } | 'x' 'y';
      %%
      int main(int argc, char **argv) {
        for (int i = 1; i < argc; ++i) {
          yypslr_set_input(argv[i], strlen(argv[i]));
          printf("%d\n", yyparse());
        }
        return 0;
      }
    GRAMMAR
      out, err, status = Open3.capture3(parser, "xb", "xx")
      expect(status).to be_success, err
      expect(out).to eq("R 0\nsyntax error, unexpected 'x', expecting 'b' or 'c' or 'y'\n1\n")
    end
  end

  it "runs a default reduction before asking the lexer for the next token" do
    with_parser(<<~'GRAMMAR') do |parser|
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

  it "retains scanner rows when an action clears the lookahead" do
    with_parser(<<~GRAMMAR) do |parser|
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
      short: X %prec T { yyclearin; };
      clear: %empty;
      %%
      int main(void) {
        yypslr_set_input("xuta", 4);
        return yyparse();
      }
    GRAMMAR
      _out, err, status = Open3.capture3(parser)
      expect(status.success?).to be(true), err
    end
  end
end
