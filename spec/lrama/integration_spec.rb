# frozen_string_literal: true

require "open3"
require "rbconfig"
require "tempfile"
require "tmpdir"

RSpec.describe "integration" do
  module IntegrationHelper
    @compiled_parsers = {}

    class << self
      attr_accessor :compiled_parsers
    end

    def exec_command(command)
      `#{command}`
      raise "#{command} failed." unless $?.success?
    end

    def compiler
      ENV['COMPILER'] || "gcc"
    end

    def file_extension
      compiler.include?("++") ? ".cpp" : ".c"
    end

    def test_parser(parser_name, input, expected, expect_success: true, lrama_command_args: [], preprocess: false, debug: false, &normalize_output)
      cache_key = [parser_name, lrama_command_args, preprocess]
      unless (obj_path = IntegrationHelper.compiled_parsers[cache_key]) && File.exist?(obj_path)
        tmpdir = Dir.mktmpdir(parser_name)
        grammar_file_path = fixture_path("integration/#{parser_name}.y")
        lexer_file_path = fixture_path("integration/#{parser_name}.l")
        parser_c_path = tmpdir + "/#{parser_name}#{file_extension}"
        parser_h_path = tmpdir + "/#{parser_name}.h"
        lexer_c_path = tmpdir + "/#{parser_name}-lexer#{file_extension}"
        lexer_h_path = tmpdir + "/#{parser_name}-lexer.h"
        obj_path = tmpdir + "/#{parser_name}"

        args = %W[-H#{parser_h_path} -o#{parser_c_path}] + lrama_command_args
        if preprocess
          Tempfile.create([parser_name, ".y"]) do |file|
            out, err, status = Open3.capture3(RbConfig.ruby, exe_path("lrama"), "--only-preprocess", grammar_file_path)
            raise err unless status.success?

            file.write(out)
            file.flush
            Lrama::Command.new(args + [file.path]).run
          end
        else
          Lrama::Command.new(args + [grammar_file_path]).run
        end
        exec_command("flex --header-file=#{lexer_h_path} -o #{lexer_c_path} #{lexer_file_path}")
        exec_command("#{compiler} -Wall -O0 -g -I#{tmpdir} #{parser_c_path} #{lexer_c_path} -o #{obj_path}")
        IntegrationHelper.compiled_parsers[cache_key] = obj_path
      end

      command = [obj_path, input]
      if ENV['ENABEL_VALGRIND']
        command = ["valgrind", "--leak-check=full", "--show-leak-kinds=all", "--leak-resolution=high"] + command
        debug = true
      end

      out = err = status = nil

      Open3.popen3(*command) do |stdin, stdout, stderr, wait_thr|
        out = stdout.read
        err = stderr.read
        status = wait_thr.value
      end

      if debug
        STDERR.puts out
        STDERR.puts err
      end

      expect(status.success?).to be(expect_success), status.to_s
      expect(normalize_output ? normalize_output.call(out) : out).to eq(expected)
    end

    def generate_object(grammar_file_path, c_path, obj_path, command_args: [])
      Lrama::Command.new(%W[-d -o #{c_path}] + command_args + %W[#{grammar_file_path}]).run
      exec_command("#{compiler} -Wall -O0 #{c_path} -o #{obj_path}")
    end
  end

  include IntegrationHelper

  it "links an api.prefix parser with a separate lexer and caller" do
    Dir.mktmpdir do |dir|
      grammar = File.join(dir, "prefix.y")
      parser = File.join(dir, "prefix#{file_extension}")
      client = File.join(dir, "client#{file_extension}")
      exe = File.join(dir, "client")
      File.write(grammar, <<~YACC)
        %define api.prefix {zz}
        %locations
        %union { int num; }
        %token <num> NUMBER
        %code provides {
          int zzlex(ZZSTYPE *, ZZLTYPE *);
          void zzerror(ZZLTYPE *, const char *);
        }
        %%
        start: NUMBER { if ($1 != 42) YYABORT; };
      YACC
      File.write(client, <<~C)
        #include "prefix.h"
        int zzlex(ZZSTYPE *value, ZZLTYPE *location) {
          static int done;
          value->num = 42;
          return done++ ? ZZEOF : NUMBER;
        }
        void zzerror(ZZLTYPE *location, const char *message) {}
        int main(void) { zzdebug = 0; return zzparse(); }
      C
      Lrama::Command.new(["-d", "-o", parser, grammar]).run
      _, err, status = Open3.capture3(compiler, "-DZZDEBUG=1", parser, client, "-o", exe)
      expect(status).to be_success, err
      expect(system(exe)).to be(true)
    end
  end

  describe "api.token.raw" do
    it "emits symbol numbers in the generated token enum and omits the translation table" do
      Dir.mktmpdir do |directory|
        c_path = File.join(directory, "raw.c")
        h_path = File.join(directory, "raw.h")
        grammar_path = fixture_path("integration/api_token_raw.y")
        Lrama::Command.new(["-H#{h_path}", "-o", c_path, grammar_path]).run

        token_enum = File.read(h_path)[/enum yytokentype\b[^}]+/]
        expect(token_enum.scan(/(\w+) = (-?\d+)/)).to eq(
          [["YYEMPTY", "-2"], ["YYEOF", "0"], ["YYerror", "1"], ["YYUNDEF", "2"],
           ["NUM", "3"], ["PLUS", "4"], ["MINUS", "5"], ["STAR", "6"],
           ["SLASH", "7"], ["LPAREN", "8"], ["RPAREN", "9"]]
        )
        expect(File.read(c_path)).not_to match(/\byytranslate\s*\[/)
      end
    end

    it "parses an expression with the generated token constants" do
      test_parser("api_token_raw", "( 1 + 2 ) * 3", "=> 9")
    end

    it "parses an expression when error recovery is enabled" do
      test_parser("api_token_raw", "( 1 + 2 ) * 3", "=> 9", lrama_command_args: ["-e"])
    end
  end

  [:lalr, :ielr].each do |lr_type|
    it "preserves nonassociative errors after removing obsolete #{lr_type} S/R conflicts" do
      Dir.mktmpdir do |directory|
        c_path = File.join(directory, "resolved_shift#{file_extension}")
        obj_path = File.join(directory, "resolved_shift")
        generate_object(fixture_path("ielr/resolved_shift_conflicts.y"), c_path, obj_path,
                        command_args: ["-Dlr.type=#{lr_type}"])

        {"ac" => true, "abx" => false, "aby" => false, "abz" => false, "" => false}.each do |input, accepted|
          _, error, status = Open3.capture3(obj_path, input)
          expect(status.success?).to be(accepted), "#{input}: #{error}"
        end
      end
    end

    it "does not create errors from discarded shifts in #{lr_type} parsers" do
      Dir.mktmpdir do |directory|
        c_path = File.join(directory, "discarded_shift#{file_extension}")
        obj_path = File.join(directory, "discarded_shift")
        generate_object(fixture_path("ielr/discarded_shift_conflicts.y"), c_path, obj_path,
                        command_args: ["-Dlr.type=#{lr_type}"])

        {"abx" => true, "aby" => false, "abz" => false, "ab" => false}.each do |input, accepted|
          _, error, status = Open3.capture3(obj_path, input)
          expect(status.success?).to be(accepted), "#{input}: #{error}"
        end
      end
    end

    it "honors discarded reduction lookaheads in #{lr_type} parsers" do
      Dir.mktmpdir do |directory|
        c_path = File.join(directory, "selected_lookaheads#{file_extension}")
        obj_path = File.join(directory, "selected_lookaheads")
        generate_object(fixture_path("ielr/selected_reduction_lookaheads.y"), c_path, obj_path,
                        command_args: ["-Dlr.type=#{lr_type}"])

        {"aby" => true, "ac" => true, "abx" => false, "abz" => false}.each do |input, accepted|
          _, error, status = Open3.capture3(obj_path, input)
          expect(status.success?).to be(accepted), "#{input}: #{error}"
        end
      end
    end

    it "ignores shifts from nonproductive rules in #{lr_type} parsers" do
      Dir.mktmpdir do |directory|
        c_path = File.join(directory, "nonproductive#{file_extension}")
        obj_path = File.join(directory, "nonproductive")
        generate_object(fixture_path("ielr/nonproductive_rules.y"), c_path, obj_path,
                        command_args: ["-Dlr.type=#{lr_type}"])

        {"ax" => 0, "axax" => 1}.each do |input, expected_status|
          _, error, status = Open3.capture3(obj_path, input)
          expect(status.exitstatus).to eq(expected_status), "#{input}: #{error}"
        end
      end
    end

    it "prefers the earlier empty rule in #{lr_type} R/R conflicts" do
      Dir.mktmpdir do |directory|
        c_path = File.join(directory, "reduce_order#{file_extension}")
        obj_path = File.join(directory, "reduce_order")
        generate_object(fixture_path("ielr/reduce_reduce_rule_order.y"), c_path, obj_path,
                        command_args: ["-Dlr.type=#{lr_type}"])

        {"abx" => true, "aby" => false}.each do |input, accepted|
          _, error, status = Open3.capture3(obj_path, input)
          expect(status.success?).to be(accepted), "#{input}: #{error}"
        end
      end
    end
  end

  it "counts an unresolved shift conflict once when both predecessor paths shift" do
    Dir.mktmpdir do |directory|
      c_path = File.join(directory, "dominant_shift#{file_extension}")
      obj_path = File.join(directory, "dominant_shift")
      expect { generate_object(fixture_path("ielr/dominant_shift.y"), c_path, obj_path) }.not_to raise_error

      {"x+" => "+", "!x+" => "+", "x-" => "-", "!x-" => "-", "!x" => "x"}.each do |input, action|
        output, error, status = Open3.capture3(obj_path, input)
        expect(status.exitstatus).to eq(0), "#{input}: #{error}"
        expect(output).to eq(action)
      end
    end
  end

  it "keeps an unconditional empty reduction when splitting IELR states" do
    Dir.mktmpdir do |directory|
      c_path = File.join(directory, "empty_reduction#{file_extension}")
      obj_path = File.join(directory, "empty_reduction")
      generate_object(fixture_path("ielr/unconditional_empty_reduction.y"), c_path, obj_path)

      {"x+" => "2", "!x+" => "1", "x" => "1"}.each do |input, action|
        output, error, status = Open3.capture3(obj_path, input)
        expect(status.exitstatus).to eq(0), "#{input}: #{error}"
        expect(output).to eq(action)
      end

      _, error, status = Open3.capture3(obj_path, "!x++")
      expect(status.exitstatus).to eq(1), "!x++: #{error}"
    end
  end

  it "keeps a nonassociative error separate from a reduction in IELR states" do
    Dir.mktmpdir do |directory|
      c_path = File.join(directory, "annotation_order#{file_extension}")
      obj_path = File.join(directory, "annotation_order")
      generate_object(fixture_path("ielr/annotation_conflict_order.y"), c_path, obj_path)

      {"ax+" => 0, "x+" => 1, "ax" => 0, "+x+" => 0}.each do |input, expected_status|
        _, error, status = Open3.capture3(obj_path, input)
        expect(status.exitstatus).to eq(expected_status), "#{input}: #{error}"
      end
    end
  end

  it "propagates initial item lookaheads through recursive IELR rules" do
    Dir.mktmpdir do |directory|
      c_path = File.join(directory, "initial_lookaheads#{file_extension}")
      obj_path = File.join(directory, "initial_lookaheads")
      generate_object(fixture_path("ielr/initial_item_lookaheads.y"), c_path, obj_path)

      {"caad" => 0, "cdbad" => 0, "d" => 0, "caa" => 1, "cdba" => 1}.each do |input, expected_status|
        _, error, status = Open3.capture3(obj_path, input)
        expect(status.exitstatus).to eq(expected_status), "#{input}: #{error}"
      end
    end
  end

  it "preserves distinct IELR annotation contributions through nullable recursive rules" do
    Dir.mktmpdir do |directory|
      c_path = File.join(directory, "distinct_annotations#{file_extension}")
      obj_path = File.join(directory, "distinct_annotations")
      generate_object(fixture_path("ielr/distinct_annotation_contributions.y"), c_path, obj_path)

      {"bbc" => true, "" => true, "c" => true, "bc" => true, "b" => false, "bb" => false}.each do |input, accepted|
        _, error, status = Open3.capture3(obj_path, input)
        expect(status.success?).to be(accepted), "#{input}: #{error}"
      end
    end
  end

  it "accepts all paths through nested IELR rules" do
    Dir.mktmpdir do |directory|
      c_path = File.join(directory, "nested#{file_extension}")
      obj_path = File.join(directory, "nested")
      generate_object(fixture_path("ielr/nested_rule_contributions.y"), c_path, obj_path)

      %w[axyd axye bxyd bxye].each do |input|
        _, error, status = Open3.capture3(obj_path, input)
        expect(status.success?).to be(true), "#{input}: #{error}"
      end
      ["", "axy", "axyde", "cxyd", "axxd", "xyde"].each do |input|
        _, _, status = Open3.capture3(obj_path, input)
        expect(status.success?).to be(false), input
      end
    end
  end

  it "accepts all paths through shared multi-symbol IELR reductions" do
    Dir.mktmpdir do |directory|
      c_path = File.join(directory, "multiple_predecessors#{file_extension}")
      obj_path = File.join(directory, "multiple_predecessors")
      generate_object(fixture_path("ielr/multiple_predecessor_lookaheads.y"), c_path, obj_path)

      %w[axyd axye bxyd bxye].each do |input|
        _, error, status = Open3.capture3(obj_path, input)
        expect(status.success?).to be(true), "#{input}: #{error}"
      end
      ["", "axy", "axyde", "cxyd", "axxd", "xyde"].each do |input|
        _, _, status = Open3.capture3(obj_path, input)
        expect(status.success?).to be(false), input
      end
    end
  end

  it "uses structured tags in declarations and explicit references" do
    c_path = Dir.tmpdir + "/structured_tags#{file_extension}"
    obj_path = Dir.tmpdir + "/structured_tags"
    generate_object(fixture_path("integration/structured_tags.y"), c_path, obj_path)

    output, status = Open3.capture2(obj_path)
    expect(status.success?).to be(true)
    expect(output).to eq("result 12\n")
  end

  it "parses tokens with mixed explicit and automatic token numbers" do
    c_path = Dir.tmpdir + "/token_numbers#{file_extension}"
    obj_path = Dir.tmpdir + "/token_numbers"
    generate_object(fixture_path("integration/token_numbers.y"), c_path, obj_path)

    output, error, status = Open3.capture3(obj_path)
    expect(status.success?).to be(true), error
    expect(output).to eq("accepted\n")
  end

  # Clear cache after all tests to save memory
  after(:all) do
    IntegrationHelper.compiled_parsers.clear
  end

  describe "calculator" do
    it "returns 9 for '(1+2)*3'" do
      test_parser("calculator", "( 1 + 2 ) * 3", "=> 9")
    end
  end

  describe "parser without %union (YYSTYPE defaults to int)" do
    it "returns 6 for '1 + 2 + 3'" do
      test_parser("no_union", "1 + 2 + 3", "=> 6\n")
    end
  end

  it "prologue and epilogue are optional" do
    test_parser("prologue_epilogue_optional", "", "")
  end

  it "contains at reference in action" do
    test_parser("contains_at_reference", "", "")
  end

  describe "YYDEBUG and multiple parameters are enabled" do
    it "returns 9 for '(1+2)*3'" do
      test_parser("params", "(1+2)*3", "=> 9")
    end

    it "passes all parser parameters to yyerror" do
      test_parser("params", "(1+)", "errors: 1", expect_success: false)
    end
  end

  describe "%define parse.error custom" do
    it "passes the unexpected token, location, expected tokens and parse parameters to the reporter" do
      test_parser("parse_error_custom", "12", "input:7:2: expected '+', got NUMBER\nstatus 1\n", expect_success: false)
    end

    it "lets the reporter use the verbose message" do
      test_parser("parse_error_custom", "1+", "input:7:3: syntax error, unexpected end of file, expecting NUMBER\nstatus 1\n", expect_success: false)
    end

    it "propagates memory exhaustion from the reporter" do
      ["!", "?"].each do |input|
        test_parser("parse_error_custom", input, "input:7:1: memory exhausted\nstatus 2\n", expect_success: false)
      end
    end
  end

  describe "YY_UNLIKELY defined by the user" do
    it "is used by the debug branches of the skeleton" do
      test_parser("unlikely", "(1+2)*3", "=> 9 (YY_UNLIKELY is used)")
    end
  end

  describe "named references" do
    it "returns 3 for '1 2 +" do
      test_parser("named_references", "1 2 +", "expr[ex-left] (1): 1.0-1.1. expr[ex.right] (1): 1.2-1.3. line (1): 1.0-1.5. => 3")
    end
  end

  describe "typed midrule actions" do
    it "returns 4 for '1 2 +" do
      test_parser("typed_midrule_actions", "1 2 +", "=> 4")
    end
  end

  describe "parameterized rules" do
    [false, true].each do |preprocess|
      it "preserves semantic actions after #{preprocess ? 'grammar preprocessing' : 'normal expansion'}" do
        expected = <<~STR
          odd: 1
          even: 2
          odd: 3
          even: 4
        STR
        test_parser("parameterized", "1 \n 2; 3 4", expected, preprocess: preprocess)
      end

      it "preserves the value of a midrule action after #{preprocess ? 'grammar preprocessing' : 'normal expansion'}" do
        test_parser("parameterized", ";1 2", "101", preprocess: preprocess)
      end

      it "keeps the final action before %prec after #{preprocess ? 'grammar preprocessing' : 'normal expansion'}" do
        test_parser("parameterized", ";2", "12", preprocess: preprocess)
      end
    end
  end

  it "does not splice an inline action into the enclosing C expression" do
    Dir.mktmpdir do |directory|
      grammar_path = File.join(directory, "inline_fragment.y")
      c_path = File.join(directory, "inline_fragment#{file_extension}")
      File.write(grammar_path, <<~YACC)
        %locations
        %code provides {
        static int yylex(YYSTYPE *value, YYLTYPE *location) { return 0; }
        static void yyerror(YYLTYPE *location, const char *message) {}
        }
        %rule %inline op: '+' { + };
        %%
        expression: op { $$ = 1 $1 2; };
      YACC
      Lrama::Command.new(["-o", c_path, grammar_path]).run
      _, _, status = Open3.capture3(compiler, "-fsyntax-only", c_path)

      expect(status.success?).to be(false)
    end
  end

  [[], ["--no-inline"]].each do |options|
    it "preserves inline values and locations with #{options.first || 'inlining enabled'}" do
      Dir.mktmpdir do |directory|
        c_path = File.join(directory, "inline_actions#{file_extension}")
        obj_path = File.join(directory, "inline_actions")
        generate_object(fixture_path("integration/inline_actions.y"), c_path, obj_path, command_args: options)

        {
          "12345" => "249",
          "n3" => "31 31 1",
          "u7" => "3",
          "cpab" => "4",
          "xpab" => "1..3",
          "xp" => "1..7",
          "ypab" => "1..3 1..3",
          "yp" => "1..7 1..7",
          "v7" => "10",
          "b7" => "7",
          "d2" => "20 1",
          "s4" => "0 40",
          "s-4" => "1 40",
          "lab9" => "1..3 2..3",
          "l9" => "1..1 1..1",
          "m2345" => "203/41/1[1..4] 203/41/5",
          "k23" => "2 3",
          "k-23" => "2 3",
          "o9" => "9",
          "o-9" => "9",
          "p9" => "1..1 1 1",
          "p-9" => "1..2 2 2",
          "p--9" => "1..3 3 3",
          "q9" => "6..6 6 6",
          "q-9" => "1..2 2 2",
          "q--9" => "1..3 3 3",
          "qab9" => "2..2 2 2",
          "j-9" => "2..2 2 2",
          "f9" => "6..6 1",
          "fab9" => "2..2 1",
          "r-9" => "7..7 2 7",
          "t9" => "6..6 6",
          "w-9" => "6 6",
          "zgh-9" => "7 7",
        }.each do |input, expected|
          output, error, status = Open3.capture3(obj_path, input)
          expect(status.success?).to be(true), "#{input}: #{error}"
          expect(output).to eq(expected), "input #{input.inspect} produced #{output.inspect}"
        end
      end
    end
  end

  describe "PSLR parser and lexer integration" do
    it "selects the longer token in shift contexts" do
      test_parser("pslr_context", "foo>>bar", "shift\n")
    end

    it "can prefer the shorter match in template contexts" do
      test_parser("pslr_context", "foo<bar<baz>>", "template\n")
    end

    it "splits keyword and identifier contexts with the same lexeme" do
      test_parser("pslr_keyword_context", "p x if", "kw\n")
      test_parser("pslr_keyword_context", "q x if", "id\n")
    end

    it "keeps chained shift and template contexts distinct" do
      test_parser("pslr_shift_chain", "< # >", "template\n")
      test_parser("pslr_shift_chain", "@ # >> foo", "shift\n")
    end

    it "handles mixed keyword, identifier, template, and shift contexts in one grammar" do
      test_parser("pslr_mixed_context", "p # if", "kw\n")
      test_parser("pslr_mixed_context", "q # if", "id\n")
      test_parser("pslr_mixed_context", "< # >", "template\n")
      test_parser("pslr_mixed_context", "@ # >> foo", "shift\n")
    end

    it "handles template argument lists without a short-token lex-prec override" do
      test_parser("pslr_template_argument_lists", "vector<list<string>> v;", "decl\n")
      test_parser("pslr_template_argument_lists", "a >> b;", "expr\n")
    end

    it "discards layout comments that share a prefix with normal tokens" do
      test_parser("pslr_layout_comment", "a/* comment */ / b;", "ok\n")
    end

    it "reports unresolved layout scanner conflicts without an explicit length rule" do
      grammar_text = File.read(fixture_path("integration/pslr_layout_comment.y"))
        .sub("%lex-prec DIV -~ YYLAYOUT_COMMENT\n", "")
      grammar = Lrama::Parser.new(grammar_text, "integration/pslr_layout_comment_no_prec.y").parse
      grammar.prepare
      grammar.validate!
      states = Lrama::States.new(grammar, Lrama::Tracer.new(Lrama::Logger.new))
      states.compute
      states.compute_pslr
      logger = Lrama::Logger.new
      allow(logger).to receive(:error)

      expect { states.validate!(logger) }.to raise_error(SystemExit)
      expect(logger).to have_received(:error).with(a_string_including("DIV", "YYLAYOUT_COMMENT"))
    end

    it "honors fallback shortest-match length precedence" do
      test_parser("pslr_fallback_precedence", "/*a*/ b /*c*/", "COM 5\n", expect_success: false)
    end

    it "uses traditional longest match for unspecified fallback length conflicts" do
      test_parser("pslr_fallback_precedence", "ab", "B 2\n", expect_success: false)
    end

    it "honors fallback right-token length precedence" do
      test_parser("pslr_fallback_precedence", "non-euclidean", "NON 4\n", expect_success: false)
    end

    it "uses declaration order for unspecified fallback identity conflicts" do
      test_parser("pslr_fallback_precedence", "z", "ZA 1\n", expect_success: false)
    end

    it "uses explicit identity precedence before fallback declaration order" do
      test_parser("pslr_fallback_precedence", "@", "PB 1\n", expect_success: false)
    end

    it "preserves explicit identity precedence when fallback length precedence is needed" do
      test_parser("pslr_fallback_precedence", "cd", "IB 2\n", expect_success: false)
    end

    it "uses declaration order for fallback-only explicit identity cycles" do
      test_parser("pslr_fallback_precedence", "~", "CYC_A 1\n", expect_success: false)
    end

    it "returns YYEOF for empty input in PSLR pseudo-scan helpers" do
      test_parser("pslr_fallback_precedence", "__empty__", "EOF 0 0 0 0\n")
    end

    it "synthesizes implicit literal token patterns for parser-state rows" do
      test_parser("pslr_implicit_literal", "x;", "ok\n")
    end

    it "uses implicit literal token patterns in the fallback row" do
      test_parser("pslr_implicit_literal", "__fallback_semi__", "SEMI 1 0\n")
    end

    it "does not use fallback longest rules for normal parser-state rows" do
      grammar_text = <<~GRAMMAR
        %define lr.type pslr
        %token-pattern A /a/
        %token-pattern B /ab/

        %%

        start
          : A
          | B
          ;
      GRAMMAR
      grammar = Lrama::Parser.new(grammar_text, "integration/pslr_normal_conflict.y").parse
      grammar.prepare
      grammar.validate!
      states = Lrama::States.new(grammar, Lrama::Tracer.new(Lrama::Logger.new))
      states.compute
      states.compute_pslr
      logger = Lrama::Logger.new
      allow(logger).to receive(:error)

      expect { states.validate!(logger) }.to raise_error(SystemExit)
      expect(logger).to have_received(:error).with(a_string_including("unresolved PSLR scanner conflict", "A", "B"))
    end

    it "does not use fallback declaration order for normal parser-state identity cycles" do
      grammar_text = <<~GRAMMAR
        %define lr.type pslr
        %token-pattern A /a/
        %token-pattern B /a/
        %token-pattern C /a/

        %lex-prec A <- B
        %lex-prec B <- C
        %lex-prec C <- A

        %%

        start
          : A
          | B
          | C
          ;
      GRAMMAR
      grammar = Lrama::Parser.new(grammar_text, "integration/pslr_normal_identity_cycle.y").parse
      grammar.prepare
      grammar.validate!
      states = Lrama::States.new(grammar, Lrama::Tracer.new(Lrama::Logger.new))
      states.compute
      states.compute_pslr
      logger = Lrama::Logger.new
      allow(logger).to receive(:error)

      expect { states.validate!(logger) }.to raise_error(SystemExit)
      expect(logger).to have_received(:error).with(a_string_including("unresolved PSLR scanner conflict", "A", "B", "C"))
    end

    it "consumes an unmatched PSLR character token before reporting an error" do
      test_parser("pslr_template_argument_lists", "$", "", expect_success: false)
    end
  end

  describe "PSLR pure mode (api.pslr.lexer generated)" do
    def compile_pure_parser(layout_buffer_size: nil)
      tmpdir = Dir.tmpdir
      grammar_file_path = fixture_path("integration/pslr_pure.y")
      suffix = layout_buffer_size ? "_layout_#{layout_buffer_size}" : ""
      c_path = tmpdir + "/pslr_pure#{suffix}#{file_extension}"
      h_path = tmpdir + "/pslr_pure.h"
      obj_path = tmpdir + "/pslr_pure#{suffix}"
      cache_key = "pslr_pure#{suffix}"

      unless IntegrationHelper.compiled_parsers[cache_key] && File.exist?(obj_path)
        Lrama::Command.new(%W[-H#{h_path} -o#{c_path} #{grammar_file_path}]).run
        buffer_define = layout_buffer_size ? "-DYYPSLR_LAYOUT_BUFFER_SIZE=#{layout_buffer_size}" : ""
        exec_command("#{compiler} -Wall -O0 -g -I#{tmpdir} #{buffer_define} #{c_path} -o #{obj_path}")
        IntegrationHelper.compiled_parsers[cache_key] = true
      end

      obj_path
    end

    it "parses input with the generated lexer, skipping layout and running token actions" do
      obj_path = compile_pure_parser

      out, _err, status = Open3.capture3(obj_path, "1 + 23 +\t4")
      expect(status.success?).to be true
      expect(out).to eq("=> 28\n")
    end

    it "reports a syntax error for invalid input" do
      obj_path = compile_pure_parser

      _out, _err, status = Open3.capture3(obj_path, "1 + + 2")
      expect(status.success?).to be false
    end

    it "grows the initial layout buffer to retain longer layout" do
      obj_path = compile_pure_parser(layout_buffer_size: 4)

      out, _err, status = Open3.capture3(obj_path, "  1")
      expect(status.success?).to be true
      expect(out).to eq("=> 1\n")

      out, _err, status = Open3.capture3(obj_path, "    1")
      expect(status.success?).to be true
      expect(out).to eq("=> 1\n")
    end

    it "computes canonical LR(1) tables when pslr.tables is canonical-lr" do
      base_source = <<~GRAMMAR
        %token-pattern LT /</
        %token-pattern START /@/
        %token-pattern MARK /#/
        %token-pattern RSHIFT />>/
        %token-pattern RANGLE />/
        %token-pattern ID /[a-z]+/
        %lex-no-tie RANGLE RSHIFT

        %%

        program
          : template_expr
          | shift_expr
          ;

        template_expr
          : LT shared RANGLE
          ;

        shift_expr
          : START shared RSHIFT ID
          ;

        shared
          : MARK
          ;
      GRAMMAR

      states_by_tables = ["ielr", "canonical-lr"].map do |tables|
        source = "%define lr.type pslr\n%define pslr.tables #{tables}\n" + base_source
        grammar = Lrama::Parser.new(source, "integration/pslr_tables_#{tables}.y").parse
        grammar.prepare
        grammar.validate!
        states = Lrama::States.new(grammar, Lrama::Tracer.new(Lrama::Logger.new))
        states.compute
        states.compute_pslr
        states
      end

      ielr_states, canonical_states = states_by_tables
      expect(canonical_states.states_count).to be >= ielr_states.states_count
      expect(canonical_states.scanner_accepts_table).not_to be_nil
    end

    it "rejects pure mode when a terminal has no token pattern" do
      grammar_text = <<~GRAMMAR
        %define lr.type pslr
        %define api.pslr.lexer generated
        %token NUM UNCOVERED
        %token-pattern NUM /[0-9]+/

        %%

        start
          : NUM
          | UNCOVERED
          ;
      GRAMMAR
      grammar = Lrama::Parser.new(grammar_text, "integration/pslr_pure_uncovered.y").parse
      grammar.prepare
      grammar.validate!
      states = Lrama::States.new(grammar, Lrama::Tracer.new(Lrama::Logger.new))
      states.compute
      states.compute_pslr
      logger = Lrama::Logger.new
      allow(logger).to receive(:error)

      expect { states.validate!(logger) }.to raise_error(SystemExit)
      expect(logger).to have_received(:error).with(a_string_including("UNCOVERED"))
    end
  end

  describe "user defined parameterized rules" do
    [false, true].each do |preprocess|
      it "preserves semantic actions after #{preprocess ? 'grammar preprocessing' : 'normal expansion'}" do
        expected = <<~STR
          (2, 3)
          (2, 3)
          (-2, -1)
          pair even odd: 5
          (1, 0)
          (1, 0)
          (-2, -1)
          pair odd even: 1
        STR
        test_parser("user_defined_parameterized", "2 3 ; 1 0", expected, preprocess: preprocess)
      end
    end
  end

  describe "%printer" do
    it "prints messages" do
      expected = <<~STR.chomp
        val1: 1
        val1: 1
        val1: 1
        expr: 1
        val1: 2
        val1: 2
        val1: 2
        expr: 2
        val1: 3
        val1: 3
        val1: 3
        expr: 3
        expr: 2
        expr: 3
        expr: 6
        expr: 1
        expr: 6
        val2: 7
        val2: 7
        expr: 7
        expr: 7
        => 7
      STR

      test_parser("printers", "1 + 2 * 3", expected)
      test_parser("printers", "1 + 2 * 3", expected, preprocess: true)
    end
  end

  describe "%destructor" do
    it "prints messages when symbol is discarded" do
      expected = <<~STR
        destructor for expr: 1
        line for expr: 45
      STR
      test_parser("destructors", "1 +", expected, expect_success: false)
      test_parser("destructors", "1 +", "destructor for expr: 1\n", expect_success: false, preprocess: true) do |output|
        output.lines.reject { |line| line.start_with?("line for ") }.join
      end

      expected = <<~STR
        destructor for val2: 1
        line for val2: 35
      STR
      test_parser("destructors", "+ 1 -", expected, expect_success: false)

      expected = <<~STR
        => 3
        destructor for val1: 3
        line for val1: 30
      STR
      test_parser("destructors", "1 + 2 3", expected, expect_success: false)

      expected = <<~STR
        destructor for val4: 10
        line for val4: 40
        destructor for expr: 1
        line for expr: 45
      STR
      test_parser("destructors", "1 * ", expected, expect_success: false)
    end
  end

  describe "__LINE__ of each place" do
    it "prints line number of each place" do
      expected = <<~STR
        line_pre_program: 33
        line_1: 15
        line_2: 57
        line_post_program: 39
      STR

      test_parser("line_number", "1 + 2", expected)
    end
  end

  describe "after_shift, before_reduce & after_reduce" do
    it "returns 9 for '(1+2)*3'" do
      expected = <<~STR
        after-shift: 12
        after-shift: 12
        before-reduce: 18, 1
        after-reduce: 24, 1
        after-shift: 12
        after-shift: 12
        before-reduce: 18, 1
        after-reduce: 24, 1
        before-reduce: 18, 3
        + (-3, -2, -1)
        after-reduce: 24, 3
        after-shift: 12
        before-reduce: 18, 3
        (...) (-3, -2, -1)
        after-reduce: 24, 3
        after-shift: 12
        after-shift: 12
        before-reduce: 18, 1
        after-reduce: 24, 1
        before-reduce: 18, 3
        * (-3, -2, -1)
        after-reduce: 24, 3
        before-reduce: 18, 1
        => 9
        after-reduce: 24, 1
        after-shift: 12
      STR

      test_parser("after_shift", "( 1 + 2 ) * 3", expected)
      without_source_lines = ->(output) { output.gsub(/^(after-shift|before-reduce|after-reduce): \d+/, '\1') }
      test_parser("after_shift", "( 1 + 2 ) * 3", without_source_lines.call(expected), preprocess: true, &without_source_lines)

      expected = <<~STR
        after-shift: 12
        before-reduce: 18, 1
        after-reduce: 24, 1
        after-shift: 12
        after-pop-stack: 36, 1
        after-pop-stack: 36, 1
        after-shift-error-token: 30
        before-reduce: 18, 1
        error (-1)
        after-reduce: 24, 1
        after-pop-stack: 36, 1
        after-shift-error-token: 30
        before-reduce: 18, 1
        error (-1)
        after-reduce: 24, 1
        after-pop-stack: 36, 1
        after-shift-error-token: 30
        before-reduce: 18, 1
        error (-1)
        after-reduce: 24, 1
        after-shift: 12
      STR

      test_parser("after_shift", "1 * + 2", expected)
    end
  end

  describe "error_recovery" do
    it "returns 101 for '(1+)'" do
      # (1+) #=> 101
      # '100' is complemented
      expected = "=> 101 (normal shift: 1, recovery shift: 1, " \
                 "normal shift after recovery: 1)"
      test_parser("error_recovery", "(1+)", expected, lrama_command_args: %W[-e])
    end

    it "inserts a missing ')' before EOF" do
      expected = "=> 3 (normal shift: 1, recovery shift: 1, " \
                 "normal shift after recovery: 0)"
      test_parser("error_recovery", "(1+2", expected, lrama_command_args: %w[-e])
    end

    it "recovers with a user-defined YYSTYPE" do
      Dir.mktmpdir do |dir|
        grammar = File.join(dir, "recovery.y")
        parser = File.join(dir, "recovery#{file_extension}")
        exe = File.join(dir, "recovery")
        File.write(grammar, <<~YACC)
          %{
          #include <stdio.h>
          struct value { int num; };
          #define YYSTYPE struct value
          #define YYSTYPE_IS_DECLARED 1
          %}
          %locations
          %code provides {
            static int yylex(YYSTYPE *, YYLTYPE *);
            static void yyerror(YYLTYPE *, const char *);
          }
          %token NUM
          %error-token { $$.num = 100; } NUM
          %%
          start: '(' NUM '+' NUM ')' { printf("%d", $2.num + $4.num); };
          %%
          static int yylex(YYSTYPE *value, YYLTYPE *location) {
            static const int tokens[] = {'(', NUM, '+', ')', 0};
            static int i;
            value->num = 1;
            return tokens[i++];
          }
          static void yyerror(YYLTYPE *location, const char *message) {}
          int main(void) { return yyparse(); }
        YACC
        Lrama::Command.new(["-e", "-o", parser, grammar]).run
        _, err, status = Open3.capture3(compiler, parser, "-o", exe)
        expect(status).to be_success, err
        out, err, status = Open3.capture3(exe)
        expect([out, err, status.success?]).to eq(["101", "", true])
      end
    end
  end

  describe "%define lr.eliminate-unit-rules" do
    let(:args) { %w[-Dlr.eliminate-unit-rules] }

    it "returns the values and the locations of the unit rules" do
      test_parser("eliminate_unit_rules", "1 + 2 * 3", "factor 1.8-1.9 term 1.4-1.9 => 7 1.0-1.9", lrama_command_args: args)
      test_parser("eliminate_unit_rules", "(1 + 2) * (3)", "term 1.5-1.6 factor 1.10-1.13 => 9 1.0-1.13", lrama_command_args: args)
    end

    it "discards the symbols reduced by the unit rules on errors" do
      test_parser("eliminate_unit_rules", "1 + )", "discard expr 1 ", expect_success: false, lrama_command_args: args)
    end

    # The hooks are not called for the reductions eliminated, which change
    # nothing on the value stack, so a stack kept by the hooks stays the same.
    it "keeps a stack of the hooks in sync with the value stack" do
      [
        ["1 + 2 * 3", "=> 7 (7) depth 1", 9, 3],
        ["(1 + 2) * (3)", "=> 9 (9) depth 1", 15, 5],
        ["2 * (1 + ) + 3", "error (-1) => 3 (3) depth 1", 12, 4],
      ].each do |input, result, reduces, eliminated_reduces|
        test_parser("eliminate_unit_rules_hooks", input, "#{result} reduces #{reduces}\n")
        test_parser("eliminate_unit_rules_hooks", input, "#{result} reduces #{eliminated_reduces}\n", lrama_command_args: args)
        test_parser("eliminate_unit_rules_hooks", input, "#{result} reduces #{reduces}\n", lrama_command_args: %w[-Dlr.eliminate-unit-rules=false])
      end
    end

    it "calls the hooks in the same way with the trace" do
      ENV["YYDEBUG"] = "1"
      [
        ["1 + 2 * 3", "=> 7 (7) depth 1", 3],
        ["(1 + 2) * (3)", "=> 9 (9) depth 1", 5],
        ["2 * (1 + ) + 3", "error (-1) => 3 (3) depth 1", 4],
      ].each do |input, result, eliminated_reduces|
        test_parser("eliminate_unit_rules_hooks", input, "#{result} reduces #{eliminated_reduces}\n", lrama_command_args: args)
      end
    ensure
      ENV.delete("YYDEBUG")
    end

    it "discards the same symbols on errors" do
      expected = <<~STR
        destructor for expr: 1
        line for expr: 45
      STR
      test_parser("destructors", "1 +", expected, expect_success: false, lrama_command_args: args)

      expected = <<~STR
        destructor for val4: 10
        line for val4: 40
        destructor for expr: 1
        line for expr: 45
      STR
      test_parser("destructors", "1 * ", expected, expect_success: false, lrama_command_args: args)
    end

    it "recovers from errors" do
      expected = "=> 101 (normal shift: 1, recovery shift: 1, " \
                 "normal shift after recovery: 1)"
      test_parser("error_recovery", "(1+)", expected, lrama_command_args: args + %w[-e])
    end
  end

  describe "sample files" do
    let(:c_path)   { Dir.tmpdir + "/test#{file_extension}" }
    let(:obj_path) { Dir.tmpdir + "/test" }

    describe "calc.y" do
      it "evaluates expressions with operator precedence" do
        generate_object(sample_path("calc.y"), c_path, obj_path)
        output, error, status = Open3.capture3(obj_path, stdin_data: "1+2*3\n(1+2)*3\n8/2-1\n")

        expect(status.success?).to be(true), error
        expect(output.lines.map(&:chomp)).to eq(["Enter the formula:", "=> 7", "=> 9", "=> 3"])
      end
    end

    describe "parse.y" do
      it "works without errors" do
        expect { generate_object(sample_path("parse.y"), c_path, obj_path) }.not_to raise_error
      end
    end
  end

  describe "PSLR context-dependent lexing" do
    describe "Scanner FSA with overlapping patterns" do
      let(:rangle) do
        id = Lrama::Lexer::Token::Ident.new(s_value: "RANGLE")
        regex = Lrama::Lexer::Token::Regex.new(s_value: "/>/")
        Lrama::Grammar::TokenPattern.new(
          id: id,
          pattern: regex,
          lineno: 1,
          definition_order: 0
        )
      end

      let(:rshift) do
        id = Lrama::Lexer::Token::Ident.new(s_value: "RSHIFT")
        regex = Lrama::Lexer::Token::Regex.new(s_value: "/>>/")
        Lrama::Grammar::TokenPattern.new(
          id: id,
          pattern: regex,
          lineno: 1,
          definition_order: 1
        )
      end

      let(:scanner_fsa) { Lrama::ScannerFSA.new([rangle, rshift]) }

      it "recognizes both RANGLE and RSHIFT as possible matches for '>>'" do
        results = scanner_fsa.scan(">>")

        token_names = results.map { |r| r[:token].name }
        expect(token_names).to include("RANGLE")
        expect(token_names).to include("RSHIFT")
      end

      it "RANGLE matches at position 1, RSHIFT matches at position 2" do
        results = scanner_fsa.scan(">>")

        rangle_match = results.find { |r| r[:token].name == "RANGLE" }
        rshift_match = results.find { |r| r[:token].name == "RSHIFT" }

        expect(rangle_match[:position]).to eq(1)
        expect(rshift_match[:position]).to eq(2)
      end
    end

    describe "Length precedence resolution" do
      let(:lex_prec) { Lrama::Grammar::LexPrec.new }

      before do
        left = Lrama::Lexer::Token::Ident.new(s_value: "RANGLE")
        right = Lrama::Lexer::Token::Ident.new(s_value: "RSHIFT")
        lex_prec.add_rule(
          left_token: left,
          operator: Lrama::Grammar::LexPrec::SHORTEST,
          right_token: right,
          lineno: 1
        )
      end

      let(:length_prec) { Lrama::LengthPrecedences.new(lex_prec) }

      it "indicates RANGLE (shorter) should be preferred over RSHIFT (longer)" do
        expect(length_prec.prefer_shorter?("RANGLE", "RSHIFT")).to be true
      end

      it "returns :left precedence for RANGLE vs RSHIFT" do
        expect(length_prec.precedence("RANGLE", "RSHIFT")).to eq(:left)
      end
    end

    describe "Keyword vs identifier precedence" do
      let(:lex_prec) { Lrama::Grammar::LexPrec.new }

      before do
        left = Lrama::Lexer::Token::Ident.new(s_value: "ID")
        right = Lrama::Lexer::Token::Ident.new(s_value: "IF")
        lex_prec.add_rule(
          left_token: left,
          operator: Lrama::Grammar::LexPrec::IDENTITY_RIGHT_LONGEST,
          right_token: right,
          lineno: 1
        )
      end

      it "indicates IF has higher priority than ID" do
        expect(lex_prec.identity_precedes?("IF", "ID")).to be true
      end

      it "indicates ID does not have higher priority than IF" do
        expect(lex_prec.identity_precedes?("ID", "IF")).to be false
      end
    end

    describe "Full PSLR grammar compilation" do
      let(:grammar_text) do
        <<~GRAMMAR
          %define lr.type pslr
          %token-pattern RSHIFT />>/ "right shift"
          %token-pattern RANGLE />/ "right angle"
          %token-pattern LANGLE /</ "left angle"
          %token-pattern ID /[a-zA-Z_][a-zA-Z0-9_]*/

          %lex-no-tie RANGLE RSHIFT

          %%

          program
            : template_expr
            | shift_expr
            ;

          template_expr
            : ID LANGLE ID RANGLE
            | ID LANGLE ID LANGLE ID RANGLE RANGLE
            ;

          shift_expr
            : ID RSHIFT ID
            ;
        GRAMMAR
      end

      let(:grammar) do
        g = Lrama::Parser.new(grammar_text, "pslr_test.y").parse
        g.prepare
        g.validate!
        g
      end

      let(:states) do
        s = Lrama::States.new(grammar, Lrama::Tracer.new(Lrama::Logger.new))
        s.compute
        s.compute_pslr
        s
      end

      it "builds Scanner FSA from token patterns" do
        expect(states.scanner_fsa).not_to be_nil
        expect(states.scanner_fsa.states).not_to be_empty
      end

      it "keeps template angle tokens untied without using global shortest-match precedence" do
        expect(states.length_precedences).not_to be_nil
        expect(grammar.lex_tie.no_tie?("RANGLE", "RSHIFT")).to be true
        expect(states.length_precedences.resolution("RANGLE", "RSHIFT")).to eq(Lrama::LengthPrecedences::UNRESOLVED)
      end

      it "parses all 4 token patterns" do
        expect(grammar.token_patterns.size).to eq(4)
        names = grammar.token_patterns.map(&:name)
        expect(names).to include("RSHIFT", "RANGLE", "LANGLE", "ID")
      end

      it "Scanner FSA can match overlapping patterns" do
        results = states.scanner_fsa.scan(">>")
        token_names = results.map { |r| r[:token].name }

        expect(token_names).to include("RANGLE")
        expect(token_names).to include("RSHIFT")
      end

      describe "context-dependent token selection" do
        it "scanner_accepts table is built" do
          expect(states.scanner_accepts_table).not_to be_nil
        end

        it "different parser states may accept different tokens for same FSA state" do
          scanner_accepts = states.scanner_accepts_table
          scanner_fsa = states.scanner_fsa

          results = scanner_fsa.scan(">>")
          rshift_result = results.find { |r| r[:token].name == "RSHIFT" }
          rangle_result = results.find { |r| r[:token].name == "RANGLE" }

          expect(rshift_result).not_to be_nil
          expect(rangle_result).not_to be_nil
          expect(scanner_accepts.table).to be_a(Hash)
        end
      end

      describe "generated C code output" do
        let(:out) { StringIO.new }
        let(:context) { Lrama::Context.new(states) }
        let(:output) do
          Lrama::Output.new(
            out: out,
            output_file_path: "pslr_test.c",
            template_name: "bison/yacc.c",
            grammar_file_path: "pslr_test.y",
            context: context,
            grammar: grammar
          )
        end

        before do
          output.render
          out.rewind
        end

        let(:rendered) { out.read }

        it "includes yy_scanner_transition table" do
          expect(rendered).to include("yy_scanner_transition")
          expect(rendered).to include("YY_SCANNER_NUM_STATES")
        end

        it "includes yy_state_to_accepting mapping" do
          expect(rendered).to include("yy_state_to_accepting")
          expect(rendered).to include("YY_ACCEPTING_NONE")
        end

        it "includes yy_pslr_length_precedes table" do
          expect(rendered).to include("yy_pslr_length_precedes")
        end

        it "includes yy_pseudo_scan function" do
          expect(rendered).to include("yy_pseudo_scan")
          expect(rendered).to include("parser_state")
          expect(rendered).to include("match_length")
        end

        it "pseudo_scan function uses length precedences for token selection" do
          expect(rendered).to include("yy_pslr_length_precedes[pbest][pattern_index]")
        end
      end
    end
  end
end
