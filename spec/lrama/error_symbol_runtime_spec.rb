# frozen_string_literal: true

require_relative "../support/compiled_parser"

RSpec.describe "declared error symbol runtime" do
  include CompiledParser

  [false, true].each do |typed|
    it "compiles and recovers with a #{typed ? 'typed' : 'plain'} error token declaration" do
      with_compiled_parser(<<~GRAMMAR) do |executable|
        #{typed ? '%union { int value; }' : ''}
        %token #{typed ? '<value>' : ''} error
        %token A
        %code provides {
          static int yyerror(YYLTYPE *loc, const char *message)
          {
            (void)loc;
            (void)message;
            return 0;
          }
          static int yylex(YYSTYPE *value)
          {
            static int index = 0;
            static int tokens[] = { YYUNDEF, A, YYEOF };
            (void)value;
            return tokens[index++];
          }
        }
        %%
        start: error A { #{typed ? '$1 = 7;' : ''} yyerrok; };
        %%
        int main(void) { return yyparse(); }
      GRAMMAR
        _out, err, status = Open3.capture3(executable)
        expect(status.success?).to be(true), err
      end
    end
  end
end
