# frozen_string_literal: true

require_relative "../support/compiled_parser"

RSpec.describe "repair searches through default reductions" do
  include CompiledParser

  rules = {
    "one reduction" => ["a: A { actions++; $$ = $1; };", 1],
    "a default reduction competing with a shift" => ["a: A { actions++; $$ = $1; }; start: A C D D;", 1, "%token-pattern D /d/ C /c/"],
    "chained reductions" => ["a: b { actions++; $$ = $1; }; b: c { actions++; $$ = $1; }; c: A { actions++; $$ = $1; };", 3],
    "nullable reductions" => ["a: A empty { actions++; $$ = $1 + $2; }; empty: %empty { actions++; $$ = 0; };", 2],
    "nullable reductions requiring stack growth" => ["a: A #{(['empty'] * 110).join(' ')} { actions++; $$ = $1; }; empty: %empty { actions++; $$ = 0; };", 111]
  }

  [["lalr", "full"], ["pslr", nil], ["lalr", "none"]].each do |type, lac|
    rules.each do |description, (productions, action_count, patterns)|
      it "inserts a missing token after #{description} with #{type} LAC #{lac || 'default'}" do
        with_compiled_parser(<<~GRAMMAR, "-e") do |executable|
          %define lr.type #{type}
          #{lac ? "%define parse.lac #{lac}" : ""}
          %locations
          %union { int value; }
          %token-pattern <value> A /a/
          %token-pattern <value> B /b/
          #{patterns}
          %type <value> a #{description == "chained reductions" ? "b c" : ""} #{productions.include?("empty:") ? "empty" : ""}
          %error-token {
            $$ = 29;
            @$.first_line = @$.last_line = 3;
            @$.first_column = 4;
            @$.last_column = 5;
          } B
          %code provides {
            static int reads = 0;
            static int errors = 0;
            static int actions = 0;
            static int accepted = 0;
            static int yyerror(YYLTYPE *location, const char *message) {
              (void)location;
              (void)message;
              errors++;
              return 0;
            }
            static int yylex(YYSTYPE *value, YYLTYPE *location) {
              value->value = 17;
              location->first_line = location->last_line = 1;
              location->first_column = 1;
              location->last_column = 2;
              return reads++ ? YYEOF : A;
            }
          }
          %%
          start: a B {
            if ($1 != 17 || $2 != 29 || actions != #{action_count}) YYABORT;
            if (@1.first_line != 1 || @1.first_column != 1) YYABORT;
            if (@2.first_line != 3 || @2.first_column != 4 || @2.last_line != 3 || @2.last_column != 5) YYABORT;
            accepted++;
          };
          #{productions}
          %%
          int main(void) {
            return yyparse() || accepted != 1 || errors != 1 || reads != 2;
          }
        GRAMMAR
          _out, err, status = Open3.capture3(executable)
          expect(status.success?).to be(true), "#{status}: #{err}"
        end
      end
    end
  end

  def expect_repair_for_b(start_rule, initial:, limit:, lac:)
    with_compiled_parser(<<~GRAMMAR, "-e") do |parser|
      %define parse.lac #{lac}
      %token A C B
      %code provides {
        #define YYINITDEPTH #{initial}
        #define YYMAXDEPTH #{limit}
        static int yyerror(YYLTYPE *loc, const char *msg) { (void)loc; (void)msg; return 0; }
        static int yylex(YYSTYPE *value) {
          static int reads;
          (void)value;
          return reads++ ? YYEOF : B;
        }
      }
      %%
      start: #{start_rule};
      n: %empty;
      %%
      int main(void) { return yyparse(); }
    GRAMMAR
      _out, err, status = Open3.capture3(parser)
      expect(status).to be_success, "#{status}: #{err}"
    end
  end

  it "skips a repair that would exhaust the parser stack during replay" do
    expect_repair_for_b("A n n B { YYABORT; } | C B", initial: 3, limit: 5, lac: "full")
  end

  it "uses the initial stack even when the growth limit is smaller" do
    expect_repair_for_b("A #{"n " * 110}B", initial: 200, limit: 3, lac: "none")
  end
end
