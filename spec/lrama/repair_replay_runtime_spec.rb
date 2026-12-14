# frozen_string_literal: true

require_relative "../support/compiled_parser"

RSpec.describe "repair token replay" do
  include CompiledParser

  [["lalr", "full"], ["pslr", nil], ["lalr", "none"]].each do |type, lac|
    [false, true].each do |multiple|
      it "replays #{multiple ? 'multiple repairs' : 'a repair'} and the saved lookahead with #{type} LAC #{lac || 'default'}" do
        with_compiled_parser(<<~GRAMMAR, "-e") do |executable|
          %define lr.type #{type}
          #{lac ? "%define parse.lac #{lac}" : ""}
          %locations
          %union { int value; }
          %token-pattern <value> A /a/
          %token-pattern <value> N /n/
          %token-pattern <value> B /b/
          #{multiple ? "%token-pattern <value> M /m/" : ""}
          %type <value> n #{multiple ? "m" : ""}
          %error-token {
            $$ = 22;
            @$.first_line = @$.last_line = 3;
            @$.first_column = 4;
            @$.last_column = 5;
          } N
          #{multiple ? "%error-token { $$ = 44; @$.first_line = @$.last_line = 4; @$.first_column = 5; @$.last_column = 6; } M" : ""}
          %code provides {
            #define YYMAXREPAIR() #{multiple ? 2 : 1}
            #define YYERROR_RECOVERY_ENABLED() (!replaying)
            static int replaying = 0;
            static int reads = 0;
            static int errors = 0;
            static int accepted = 0;
            static int yyerror(YYLTYPE *location, const char *message) {
              (void)location;
              (void)message;
              errors++;
              return 0;
            }
            static int yylex(YYSTYPE *value, YYLTYPE *location) {
              const int tokens[] = { A, B, YYEOF };
              const int values[] = { 11, 33, 0 };
              int index = reads < 3 ? reads : 2;
              value->value = values[index];
              location->first_line = location->last_line = index ? 5 : 1;
              location->first_column = index ? 6 : 2;
              location->last_column = index ? 7 : 3;
              reads++;
              return tokens[index];
            }
          }
          %%
          start: A n #{multiple ? "m" : ""} B {
            if ($1 != 11 || $2 != 22 || $#{multiple ? 4 : 3} != 33) YYABORT;
            if (@2.first_line != 3 || @2.first_column != 4 || @2.last_line != 3 || @2.last_column != 5) YYABORT;
            if (@#{multiple ? 4 : 3}.first_line != 5 || @#{multiple ? 4 : 3}.first_column != 6
                || @#{multiple ? 4 : 3}.last_line != 5 || @#{multiple ? 4 : 3}.last_column != 7) YYABORT;
            #{multiple ? "if ($3 != 44 || @3.first_line != 4 || @3.first_column != 5 || @3.last_line != 4 || @3.last_column != 6) YYABORT;" : ""}
            accepted++;
          };
          n: N { replaying = 1; $$ = $1; };
          #{multiple ? "m: M;" : ""}
          %%
          int main(void) {
            return yyparse() || accepted != 1 || errors != 1 || reads != 3;
          }
        GRAMMAR
          _out, err, status = Open3.capture3(executable)
          expect(status.success?).to be(true), "#{status}: #{err}"
        end
      end
    end
  end

  it "does not insert an end of input to discard the saved lookahead" do
    with_compiled_parser(<<~'GRAMMAR', "-e") do |parser|
      %define parse.lac full
      %token A B
      %code provides {
        static int yyerror(YYLTYPE *loc, const char *msg) { (void)loc; (void)msg; return 0; }
        static int yylex(YYSTYPE *value) {
          static int index;
          const int tokens[] = { A, B, YYEOF };
          (void)value;
          return index < 3 ? tokens[index++] : YYEOF;
        }
      }
      %%
      start: A | B;
      %%
      int main(void) { return yyparse() != 1; }
    GRAMMAR
      _out, err, status = Open3.capture3(parser)
      expect(status).to be_success, "#{status}: #{err}"
    end
  end

  it "releases repair storage on abort and reports allocation failures" do
    with_compiled_parser(<<~'GRAMMAR', "-e") do |parser|
      %define parse.lac full
      %token A B C
      %parse-param {int *result}
      %error-token { pending++; } C
      %destructor { pending--; } C
      %destructor { discarded++; } B
      %code provides {
        #include <stdlib.h>
        static int reads, calls, live, fail_at, pending, discarded;
        static void *allocate(size_t size) {
          if (++calls == fail_at) return NULL;
          live++;
          return malloc(size);
        }
        #define YYMALLOC allocate
        #define YYFREE(ptr) (live--, free(ptr))
        static int yyerror(YYLTYPE *loc, int *result, const char *msg) {
          (void)loc; (void)msg; (*result)++; return 0;
        }
        static int yylex(YYSTYPE *value) { (void)value; return reads++ ? YYEOF : B; }
      }
      %%
      start: item C B;
      item: A { YYABORT; };
      %%
      int main(void) {
        int errors = 0;
        if (yyparse(&errors) != 1 || live || !calls || errors != 1 || pending || discarded != 1) return 1;
        int total = calls;
        for (fail_at = 1; fail_at <= total; ++fail_at) {
          errors = reads = calls = discarded = 0;
          if (yyparse(&errors) != 2 || live || errors != 2 || pending || discarded != 1) return 2;
        }
        return 0;
      }
    GRAMMAR
      _out, err, status = Open3.capture3(parser)
      expect(status).to be_success, "#{status}: #{err}"
    end
  end
end
