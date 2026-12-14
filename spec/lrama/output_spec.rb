# frozen_string_literal: true

require "stringio"

RSpec.describe Lrama::Output do
  let(:output) {
    Lrama::Output.new(
      out: out,
      output_file_path: output_file_path,
      template_name: "bison/yacc.c",
      grammar_file_path: grammar_file_path,
      header_out: header_out,
      header_file_path: header_file_path,
      context: context,
      grammar: grammar,
    )
  }
  let(:out) { StringIO.new }
  let(:header_out) { StringIO.new }
  let(:text) { File.read(grammar_file_path) }
  let(:grammar) do
    grammar = Lrama::Parser.new(text, grammar_file_path).parse
    grammar.prepare
    grammar.validate!
    grammar
  end
  let(:states) { s = Lrama::States.new(grammar, Lrama::Tracer.new(Lrama::Logger.new)); s.compute; s }
  let(:context) { Lrama::Context.new(states) }
  let(:grammar_file_path) { fixture_path("common/basic.y") }
  let(:output_file_path) { "y.tab.c" }
  let(:header_file_path) { "y.tab.h" }

  context 'with an untagged token and no %union' do
    let(:text) do
      <<~'GRAMMAR'
        %token NUMBER
        %printer { print($$); } NUMBER
        %destructor { discard($$); } NUMBER
        %error-token { $$ = 0; } NUMBER
        %%
        start: NUMBER;
      GRAMMAR
    end

    it 'uses the whole semantic value for $$ in %printer' do
      expect(output.symbol_actions_for_printer).to include("print((*yyvaluep));")
    end

    it 'uses the whole semantic value for $$ in %destructor' do
      expect(output.symbol_actions_for_destructor).to include("discard((*yyvaluep));")
    end

    it 'uses the whole semantic value for $$ in %error-token' do
      expect(output.symbol_actions_for_error_token).to include("(*yyvaluep) = 0;")
    end
  end

  describe "#token_enums" do
    let(:text) do
      <<~GRAMMAR
        %token A 300
        %token B 258
        %%
        start: A B;
      GRAMMAR
    end

    it "places commas between tokens even if their IDs are out of order" do
      expect(output.token_enums.lines.map(&:strip)).to eq([
        'YYEMPTY = -2,',
        'YYEOF = 0,                     /* "end of file"  */',
        'YYerror = 256,                 /* error  */',
        'YYUNDEF = 301,                 /* "invalid token"  */',
        'A = 300,                       /* A  */',
        'B = 258                        /* B  */',
      ])
    end
  end

  context 'with multiple parameter declarations' do
    let(:text) do
      <<~'GRAMMAR'
        %lex-param {int lex_only} {char *input}
        %parse-param {int parse_only}
        %param {int shared} {void *context}
        %parse-param {int *result}
        %param {int last}
        %%
        start: ;
      GRAMMAR
    end

    it 'preserves declaration order in function signatures and calls' do
      expect(output.lex_param).to eq("int lex_only, char *input, int shared, void *context, int last")
      expect(output.parse_param).to eq("int parse_only, int shared, void *context, int *result, int last")
      expect(output.lex_param_name).to eq("lex_only, input, shared, context, last")
      expect(output.parse_param_name).to eq("parse_only, shared, context, result, last")
      expect(output.user_formals).to eq(", int parse_only, int shared, void *context, int *result, int last")
      expect(output.user_args).to eq(", parse_only, shared, context, result, last")
      expect(output.yylex_formals).to eq("(&yylval, lex_only, input, shared, context, last)")
      expect(output.yyerror_args).to eq("&yylloc, parse_only, shared, context, result, last")
    end

    it 'marks each parser parameter as used separately' do
      expect(output.parse_param_use("yyvaluep", "yylocationp")).to eq(<<-C.chomp)
  YY_USE (yyvaluep);
  YY_USE (yylocationp);
  YY_USE (parse_only);
  YY_USE (shared);
  YY_USE (context);
  YY_USE (result);
  YY_USE (last);
      C
    end
  end

  describe "#int_array_to_string" do
    it "writes ten integers per line whatever the size of the array is" do
      [0, 1, 9, 10, 11, 499, 500, 501, 1000, 1234].each do |size|
        ary = Array.new(size) { |i| (i * 37) % 1000 - 100 }
        expected = ary.each_slice(10).map { |slice| "  " + slice.map { |n| format("%6d", n) }.join(",") }.join(",\n")

        expect(output.int_array_to_string(ary)).to eq(expected)
      end
    end
  end

  describe "#replace_special_variables" do
    it "replaces [@oline@] with the next line number and [@ofile@] with the quoted file name" do
      str = "a\n#line [@oline@] [@ofile@]\nb [@o [@oline@]\n\n[@ofile@][@oline@]"

      expect(output.send(:replace_special_variables, str, 'dir/y "tab".c')).to eq(
        "a\n#line 3 \"dir/y \\\"tab\\\".c\"\nb [@o 4\n\n\"dir/y \\\"tab\\\".c\"6"
      )
    end

    it "keeps the encoding and characters other than the markers" do
      str = "/* \u3042 [@oline@] */\n[@ofile@]\u3044\n"
      replaced = output.send(:replace_special_variables, str, "\u3046.c")

      expect(replaced).to eq("/* \u3042 2 */\n\"\u3046.c\"\u3044\n")
      expect(replaced.encoding).to eq(str.encoding)
    end
  end

  describe "#parse_param" do
    it "returns declaration of parse param without blanks" do
      allow(grammar).to receive(:parse_params).and_return(["struct parser_params *p"])
      expect(output.parse_param).to eq("struct parser_params *p")

      allow(grammar).to receive(:parse_params).and_return([" struct parser_params *p  "])
      expect(output.parse_param).to eq("struct parser_params *p")

      allow(grammar).to receive(:parse_params).and_return(["int i"])
      expect(output.parse_param).to eq("int i")

      allow(grammar).to receive(:parse_params).and_return([" int i  "])
      expect(output.parse_param).to eq("int i")

      allow(grammar).to receive(:parse_params).and_return(["int parse_param"])
      expect(output.parse_param).to eq("int parse_param")

      allow(grammar).to receive(:parse_params).and_return([" int parse_param  "])
      expect(output.parse_param).to eq("int parse_param")
    end
  end

  describe "#user_formals" do
    context "when parse_param exists" do
      it "returns declaration of parse param without blanks with a leading comma" do
        allow(grammar).to receive(:parse_params).and_return(["struct parser_params *p"])
        expect(output.user_formals).to eq(", struct parser_params *p")

        allow(grammar).to receive(:parse_params).and_return([" struct parser_params *p  "])
        expect(output.user_formals).to eq(", struct parser_params *p")

        allow(grammar).to receive(:parse_params).and_return(["int i"])
        expect(output.user_formals).to eq(", int i")

        allow(grammar).to receive(:parse_params).and_return([" int i  "])
        expect(output.user_formals).to eq(", int i")

        allow(grammar).to receive(:parse_params).and_return(["int parse_param"])
        expect(output.user_formals).to eq(", int parse_param")

        allow(grammar).to receive(:parse_params).and_return([" int parse_param  "])
        expect(output.user_formals).to eq(", int parse_param")
      end
    end

    context "when parse_param does not exist" do
      it "returns blank" do
        allow(grammar).to receive(:parse_params).and_return([])
        expect(output.user_formals).to eq("")
      end
    end
  end

  describe "#user_args" do
    context "when parse_param exists" do
      it "returns name of parse param without blanks with a leading comma" do
        allow(grammar).to receive(:parse_params).and_return(["struct parser_params *p"])
        expect(output.user_args).to eq(", p")

        allow(grammar).to receive(:parse_params).and_return([" struct parser_params *p  "])
        expect(output.user_args).to eq(", p")

        allow(grammar).to receive(:parse_params).and_return(["int i"])
        expect(output.user_args).to eq(", i")

        allow(grammar).to receive(:parse_params).and_return([" int i  "])
        expect(output.user_args).to eq(", i")

        allow(grammar).to receive(:parse_params).and_return(["int parse_param"])
        expect(output.user_args).to eq(", parse_param")

        allow(grammar).to receive(:parse_params).and_return([" int parse_param  "])
        expect(output.user_args).to eq(", parse_param")
      end
    end

    context "when parse_param does not exist" do
      it "returns blank" do
        allow(grammar).to receive(:parse_params).and_return([])
        expect(output.user_args).to eq("")
      end
    end
  end

  describe "#parse_param_name" do
    it "returns name of parse param" do
      allow(grammar).to receive(:parse_params).and_return(["struct parser_params *p"])
      expect(output.parse_param_name).to eq("p")

      allow(grammar).to receive(:parse_params).and_return([" struct parser_params *p  "])
      expect(output.parse_param_name).to eq("p")

      allow(grammar).to receive(:parse_params).and_return(["int i"])
      expect(output.parse_param_name).to eq("i")

      allow(grammar).to receive(:parse_params).and_return([" int i  "])
      expect(output.parse_param_name).to eq("i")

      allow(grammar).to receive(:parse_params).and_return(["int parse_param"])
      expect(output.parse_param_name).to eq("parse_param")

      allow(grammar).to receive(:parse_params).and_return([" int parse_param  "])
      expect(output.parse_param_name).to eq("parse_param")
    end
  end

  describe "#lex_param_name" do
    it "returns name of lex param" do
      allow(grammar).to receive(:lex_params).and_return(["struct parser_params *p"])
      expect(output.lex_param_name).to eq("p")

      allow(grammar).to receive(:lex_params).and_return([" struct parser_params *p  "])
      expect(output.lex_param_name).to eq("p")

      allow(grammar).to receive(:lex_params).and_return(["int i"])
      expect(output.lex_param_name).to eq("i")

      allow(grammar).to receive(:lex_params).and_return([" int i  "])
      expect(output.lex_param_name).to eq("i")

      allow(grammar).to receive(:lex_params).and_return(["int lex_param"])
      expect(output.lex_param_name).to eq("lex_param")

      allow(grammar).to receive(:lex_params).and_return([" int lex_param  "])
      expect(output.lex_param_name).to eq("lex_param")
    end
  end

  describe "#include_header" do
    around do |example|
      Dir.mktmpdir do |dir|
        Dir.chdir(dir) do
          FileUtils.mkdir_p(["ext", "~build"])
          example.run
        end
      end
    end

    context "header_file_path is not specified" do
      let(:header_file_path) { nil }

      it "returns nil" do
        expect(output.include_header).to be_nil
      end
    end

    context "header file is in the current directory" do
      let(:header_file_path) { "./y.tab.h" }

      it "returns the file name" do
        expect(output.include_header).to eq("y.tab.h")
      end
    end

    context "header file and output file are in the same parent directory" do
      let(:output_file_path) { "../y.tab.c" }
      let(:header_file_path) { "../y.tab.h" }

      it "returns the file name" do
        expect(output.include_header).to eq("y.tab.h")
      end
    end

    context "header file and output file are in the same subdirectory" do
      let(:output_file_path) { "ext/y.tab.c" }
      let(:header_file_path) { "ext/y.tab.h" }

      it "returns the file name" do
        expect(output.include_header).to eq("y.tab.h")
      end
    end

    context "the same directory is spelled differently" do
      let(:output_file_path) { "./ext/y.tab.c" }
      let(:header_file_path) { "ext/y.tab.h" }

      it "returns the file name" do
        expect(output.include_header).to eq("y.tab.h")
      end
    end

    context "directory name starts with ~" do
      let(:output_file_path) { "~build/y.tab.c" }
      let(:header_file_path) { "~build/y.tab.h" }

      it "returns the file name" do
        expect(output.include_header).to eq("y.tab.h")
      end
    end

    context "header file is in a different directory from output file" do
      let(:header_file_path) { "../include/y.tab.h" }

      it "returns the path as specified" do
        expect(output.include_header).to eq("../include/y.tab.h")
      end
    end

    context "header file path in a different directory starts with ./" do
      let(:header_file_path) { "./include/y.tab.h" }

      it "removes only the leading ./" do
        expect(output.include_header).to eq("include/y.tab.h")
      end
    end

    context "output directory path goes through a symlink and .." do
      let(:output_file_path) { "build/link/../parser.c" }
      let(:header_file_path) { File.join(Dir.pwd, "build/parser.h") }

      before do
        skip "Windows resolves .. before symlinks" if windows?
        FileUtils.mkdir_p(["build", "actual/sub"])
        File.symlink("../actual/sub", "build/link")
      end

      it "returns the path as specified" do
        expect(output.include_header).to eq(header_file_path)
      end
    end
  end

  describe "#render" do
    context "when file names contain quotes or backslashes" do
      let(:text) { "%{\nint x;\n%}\n%union { int i; }\n%%\ns: 'a' { x = 1; };\n" }
      let(:grammar_file_path) { 'src\quote"name.y' }
      let(:output_file_path) { 'build\1"parser.c' }
      let(:header_file_path) { 'build\parser.h' }

      it "quotes the grammar and output names in #line directives" do
        output.render

        grammar_name = '"src\\\\quote\"name.y"'
        expect(out.string.scan(/^#line \d+ (.*)$/).flatten.uniq).to contain_exactly(grammar_name, '"build\\\\1\"parser.c"')
        expect(header_out.string.scan(/^#line \d+ (.*)$/).flatten.uniq).to contain_exactly(grammar_name, '"build\\\\parser.h"')
      end
    end

    context "with repeated declarations" do
      let(:grammar_file_path) { "blocks.y" }
      let(:text) do
        <<~GRAMMAR
          %{ int first; %}
          %token A
          %require "3.8"
          %{ int second; %}
          %union { int i; }
          %{ YYSTYPE value; %}
          %union { char c; }
          %code top { int top; }
          %%
          start: A;
        GRAMMAR
      end

      it "places prologues and %code top around the header in source order" do
        output.render
        expect(out.string).to match(/int top;.*int first;.*int second;.*#include "y\.tab\.h".*YYSTYPE value;/m)
        expect(out.string).to include(%(#line 4 "blocks.y"\n int second;))
        expect(header_out.string).not_to include("int top;", "YYSTYPE value;")
      end

      it "emits every %union block with its own source line" do
        output.render
        expect(header_out.string).to match(/union YYSTYPE\n\{\n#line 5 "blocks.y"\n int i;.*#line 7 "blocks.y"\n char c;/m)
      end
    end

    context "header_file_path is specified" do
      before do
        output.render
        out.rewind
        header_out.rewind
      end

      it "renders C file and header file" do
        expect(out.size).not_to eq 0
        expect(header_out.size).not_to eq 0
      end

      it "doesn't include [@oline@] and [@ofile@] in files" do
        o = out.read
        h = header_out.read

        expect(o).not_to match(/\[@oline@\]/)
        expect(o).not_to match(/\[@ofile@\]/)
        expect(h).not_to match(/\[@oline@\]/)
        expect(h).not_to match(/\[@ofile@\]/)
      end

      it "doesn't include PSLR state acceptance helpers" do
        generated = out.read + header_out.read

      end
    end

    context "header_file_path is not specified" do
      let(:header_file_path) { nil }

      before do
        output.render
        out.rewind
        header_out.rewind
      end

      it "renders only C file" do
        expect(out.size).not_to eq 0
        expect(header_out.size).to eq 0
      end

      it "doesn't include [@oline@] and [@ofile@] in a file" do
        o = out.read

        expect(o).not_to match(/\[@oline@\]/)
        expect(o).not_to match(/\[@ofile@\]/)
      end
    end
  end

  describe "PSLR methods" do
    let(:token_pattern) do
      id = Lrama::Lexer::Token::Ident.new(s_value: "ID")
      regex = Lrama::Lexer::Token::Regex.new(s_value: "/[a-z]+/")
      Lrama::Grammar::TokenPattern.new(
        id: id,
        pattern: regex,
        lineno: 1,
        definition_order: 0
      )
    end

    let(:scanner_fsa) { Lrama::ScannerFSA.new([token_pattern]) }

    let(:mock_states) do
      instance_double(
        Lrama::States,
        scanner_fsa: scanner_fsa,
        scanner_accepts_table: nil,
        length_precedences: nil,
        token_patterns: [token_pattern],
        states: [],
        find_symbol_by_s_value!: instance_double(Lrama::Grammar::Symbol, token_id: 301),
        lexer_context_enabled?: false
      )
    end

    let(:mock_context) do
      instance_double(Lrama::Context, states: mock_states)
    end

    let(:mock_grammar) do
      instance_double(
        Lrama::Grammar,
        eof_symbol: instance_double(Lrama::Grammar::Symbol, name: "YYEOF"),
        error_symbol: nil,
        undef_symbol: nil,
        accept_symbol: nil,
        locations: false,
        parse_params: ["struct parse_params *p"],
        lex_params: ["struct parse_params *p"],
        pslr_defined?: true,
        pslr_state_member: "current_state",
        parse_lac_full?: true,
        pslr_lexer_generated?: false,
        token_actions: []
      )
    end

    let(:pslr_output) do
      out = StringIO.new
      Lrama::Output.new(
        out: out,
        output_file_path: "test.c",
        template_name: "bison/yacc.c",
        grammar_file_path: "test.y",
        context: mock_context,
        grammar: mock_grammar
      )
    end

    describe "#pslr_enabled?" do
      it "returns true when grammar requested PSLR output" do
        expect(pslr_output.pslr_enabled?).to be true
      end

      it "returns false when grammar did not request PSLR output" do
        allow(mock_grammar).to receive(:pslr_defined?).and_return(false)
        expect(pslr_output.pslr_enabled?).to be false
      end
    end

    describe "#pslr_scanner_enabled?" do
      it "returns true when scanner FSA is built with states" do
        expect(pslr_output.pslr_scanner_enabled?).to be true
      end

      it "returns false when scanner FSA is nil" do
        allow(mock_states).to receive(:scanner_fsa).and_return(nil)
        expect(pslr_output.pslr_scanner_enabled?).to be false
      end

      it "returns false when scanner FSA has no states" do
        empty_fsa = Lrama::ScannerFSA.new([])
        allow(mock_states).to receive(:scanner_fsa).and_return(empty_fsa)
        expect(pslr_output.pslr_scanner_enabled?).to be false
      end
    end

    describe "#scanner_transition_table" do
      it "generates C code for scanner transitions" do
        result = pslr_output.scanner_transition_table
        expect(result).to include("YY_SCANNER_NUM_STATES")
        expect(result).to include("yy_scanner_transition")
      end
    end

    describe "#pseudo_scan_function" do
      it "generates the pseudo_scan C function" do
        result = pslr_output.pseudo_scan_function
        expect(result).to include("yy_pseudo_scan")
        expect(result).to include("parser_state")
        expect(result).to include("match_length")
        expect(result).to include("yy_token_pattern_to_token_id")
        expect(result).to include("yy_scanner_fallback_next[fallback_profile][sa]")
        expect(result).to include("result->token = YYEOF")
      end

      it "takes a length-delimited input instead of a NUL-terminated string" do
        result = pslr_output.pseudo_scan_function
        expect(result).to include("size_t input_len")
        expect(result).to include("while (i < input_len)")
        expect(result).not_to include("input[i] != '\\0'")
      end
    end

    describe "#pslr_tables_and_functions" do
      it "generates all PSLR C code" do
        result = pslr_output.pslr_tables_and_functions
        expect(result).to include("PSLR(1) Scanner Tables and Functions")
        expect(result).to include("YY_SCANNER_NUM_STATES")
        expect(result).to include("yy_scanner_transition")
        expect(result).to include("yy_pseudo_scan")
        expect(result).to include("yy_token_pattern_to_token_id")
      end

      it "generates layout accumulation code" do
        result = pslr_output.pslr_tables_and_functions
        expect(result).to include("yypslr_layout_buffer")
        expect(result).to include("YYPSLR_LAYOUT_TEXT")
        expect(result).to include("YYPSLR_LAYOUT_LENGTH")
        expect(result).to include("yypslr_scan_with_layout")
      end
    end

    describe "#pslr_layout_declarations" do
      it "checks layout length before growing the buffer" do
        result = pslr_output.pslr_layout_declarations

        expect(result).to include("static int\nyypslr_layout_append")
        expect(result).to include("length > INT_MAX - scanner->length")
        expect(result).to include("YYMALLOC (capacity)")
        expect(result).not_to include("scanner->length + length")
      end
    end

    describe "#pslr_layout_scan_function" do
      it "returns an undefined token while preserving the matched length when layout allocation fails" do
        result = pslr_output.pslr_layout_scan_function

        expect(result).to include("if (!YYPSLR_LAYOUT_APPEND")
        expect(result).to include("yyresult->token = YYUNDEF;")
        expect(result).not_to include("yyresult->length = 0;")
        expect(result).to include("yyresult->is_layout = 0;")
      end
    end

    describe "#state_to_accepting_table" do
      it "generates state to accepting mapping" do
        result = pslr_output.state_to_accepting_table
        expect(result).to include("yy_state_to_accepting")
        expect(result).to include("YY_ACCEPTING_NONE")
      end
    end

    describe "#lexer_context_table_code" do
      context "when lexer context is not enabled" do
        it "returns empty string" do
          result = pslr_output.lexer_context_table_code
          expect(result).to eq("")
        end
      end

      context "when lexer context is enabled" do
        let(:lexer_contexts) do
          lcs = {}
          lcs["BEG"] = Lrama::Grammar::LexerContext.new(name: "BEG", index: 0)
          lcs["END"] = Lrama::Grammar::LexerContext.new(name: "END", index: 1)
          lcs
        end

        let(:classifier) { Lrama::LexerContextClassifier.new(lexer_contexts) }

        before do
          allow(mock_states).to receive(:lexer_context_enabled?).and_return(true)
          allow(mock_states).to receive(:lexer_context_table).and_return([0x01, 0x02, 0x01, 0x00])
          allow(mock_states).to receive(:lexer_context_classifier).and_return(classifier)
          allow(mock_grammar).to receive(:lexer_contexts).and_return(lexer_contexts)
        end

        it "generates the C context table" do
          result = pslr_output.lexer_context_table_code
          expect(result).to include("yy_lexer_context")
          expect(result).to include("yy_lexer_context_is")
          expect(result).to include("/* state 0 */")
          expect(result).to include("/* state 3 */")
        end

        it "generates defines via lexer_context_defines_code" do
          result = pslr_output.lexer_context_defines_code
          expect(result).to include("YY_CTX_BEG")
          expect(result).to include("YY_CTX_END")
        end
      end
    end

    describe "#pslr_function_declarations" do
      it "declares the PSLR helper entry points" do
        result = pslr_output.pslr_function_declarations
        expect(result).to include("int yy_pseudo_scan")
        expect(result).to include("YYPSLR_PSEUDO_SCAN_STATE")
        expect(result).to include("YYPSLR_PSEUDO_SCAN")
        expect(result).to include("YYSETSTATE_CONTEXT(CurrentState)")
      end
    end

    describe "#length_precedences_table_code" do
      let(:mock_length_prec) { Lrama::LengthPrecedences.new(Lrama::Grammar::LexPrec.new) }

      before do
        allow(mock_states).to receive(:length_precedences).and_return(mock_length_prec)
      end

      it "generates length precedences table" do
        result = pslr_output.length_precedences_table_code
        expect(result).to include("yy_pslr_length_precedes")
        expect(result).to include("old_token")
      end

      it "keeps traditional longest defaults out of the normal row table" do
        a = Lrama::Grammar::TokenPattern.new(
          id: Lrama::Lexer::Token::Ident.new(s_value: "A"),
          pattern: Lrama::Lexer::Token::Regex.new(s_value: "/a/"),
          lineno: 1,
          definition_order: 0
        )
        b = Lrama::Grammar::TokenPattern.new(
          id: Lrama::Lexer::Token::Ident.new(s_value: "B"),
          pattern: Lrama::Lexer::Token::Regex.new(s_value: "/ab/"),
          lineno: 1,
          definition_order: 1
        )
        allow(mock_states).to receive(:token_patterns).and_return([a, b])

        result = pslr_output.length_precedences_table_code

        expect(result).to include("static const int yy_pslr_length_precedes[2][2] = {\n  /* A */ {1, 0},")
      end
    end

    describe "#accepting_tokens_table" do
      it "generates accepting tokens information" do
        result = pslr_output.accepting_tokens_table
        expect(result).to include("Accepting state token IDs")
      end
    end
  end

  describe "PSLR integration in render" do
    let(:pslr_grammar_text) do
      <<~GRAMMAR
        %code requires {
          struct parse_params {
            int current_state;
          };
        }
        %define lr.type pslr
        %define api.pslr.state-member current_state
        %parse-param {struct parse_params *p}
        %lex-param {struct parse_params *p}
        %token-pattern RSHIFT />>/ "right shift"
        %token-pattern RANGLE />/ "right angle"
        %lex-prec RANGLE -s RSHIFT
        %%
        program: RSHIFT | RANGLE
      GRAMMAR
    end

    let(:pslr_grammar) do
      grammar = Lrama::Parser.new(pslr_grammar_text, "pslr_test.y").parse
      grammar.prepare
      grammar.validate!
      grammar
    end

    let(:pslr_states) do
      s = Lrama::States.new(pslr_grammar, Lrama::Tracer.new(Lrama::Logger.new))
      s.compute
      s.compute_pslr
      s
    end

    let(:pslr_context) { Lrama::Context.new(pslr_states) }
    let(:pslr_out) { StringIO.new }

    let(:pslr_full_output) do
      Lrama::Output.new(
        out: pslr_out,
        output_file_path: "pslr_test.c",
        template_name: "bison/yacc.c",
        grammar_file_path: "pslr_test.y",
        header_out: header_out,
        header_file_path: "pslr_test.h",
        context: pslr_context,
        grammar: pslr_grammar
      )
    end

    it "includes PSLR tables in rendered output" do
      pslr_full_output.render
      pslr_out.rewind
      header_out.rewind
      rendered = pslr_out.read
      rendered_header = header_out.read

      expect(rendered).to include("PSLR(1) Scanner Tables and Functions")
      expect(rendered).to include("YY_SCANNER_NUM_STATES")
      expect(rendered).to include("yy_scanner_transition")
      expect(rendered).to include("yy_pseudo_scan")
      expect(rendered).to include("yy_token_pattern_to_token_id")
      expect(rendered).to include("yy_scanner_fallback_accepts")
      expect(rendered).to include("yy_token_pattern_is_layout")
      expect(rendered).not_to include("yy_lac_check_")
      expect(rendered).not_to include("yylac_states")
      expect(rendered).to include("yy_static_decide")
      expect(rendered.index("enum { YYENOMEM = -2 };")).to be < rendered.index("yy_static_decide")
      expect(rendered.scan("if (yydecision == YYENOMEM)").size).to eq(2)
      expect(rendered_header).to include("int yy_pseudo_scan")
      expect(rendered_header).to include("yypslr_scan_result")
      expect(rendered_header).to include("YYSETSTATE_CONTEXT(CurrentState)")
      expect(rendered_header).to include("YYPSLR_PSEUDO_SCAN(Context, Input, InputLen, MatchLength)")
    end
  end

  describe "LAC (%define parse.lac)" do
    def render_grammar(text)
      grammar = Lrama::Parser.new(text, "lac_test.y").parse
      grammar.prepare
      grammar.validate!
      states = Lrama::States.new(grammar, Lrama::Tracer.new(Lrama::Logger.new))
      states.compute
      if grammar.pslr_defined?
        states.compute_pslr
      elsif grammar.ielr_defined?
        states.compute_ielr
      end
      out = StringIO.new
      Lrama::Output.new(
        out: out,
        output_file_path: "lac_test.c",
        template_name: "bison/yacc.c",
        grammar_file_path: "lac_test.y",
        context: Lrama::Context.new(states),
        grammar: grammar
      ).render
      out.rewind
      out.read
    end

    it "is enabled by default for PSLR parsers" do
      rendered = render_grammar(<<~GRAMMAR)
        %define lr.type pslr
        %token-pattern RSHIFT />>/
        %token-pattern RANGLE />/
        %lex-prec RANGLE -s RSHIFT
        %%
        program: RSHIFT | RANGLE
      GRAMMAR

      expect(rendered).not_to include("yy_lac_check_")
      expect(rendered).not_to include("yylac_states")
      expect(rendered).to include("yy_static_decide")
    end

    it "can be disabled with parse.lac none" do
      rendered = render_grammar(<<~GRAMMAR)
        %define lr.type pslr
        %define parse.lac none
        %token-pattern RSHIFT />>/
        %token-pattern RANGLE />/
        %lex-prec RANGLE -s RSHIFT
        %%
        program: RSHIFT | RANGLE
      GRAMMAR

      expect(rendered).not_to include("yy_lac_check_")
      expect(rendered).not_to include("yy_static_decide")
    end

    it "can be enabled independently of PSLR with parse.lac full" do
      rendered = render_grammar(<<~GRAMMAR)
        %define lr.type ielr
        %define parse.lac full
        %token NUM
        %%
        program: NUM
      GRAMMAR

      expect(rendered).to include("yy_static_decide")
      expect(rendered).not_to include("yy_lac_check_")
      expect(rendered).not_to include("yylac_states")
    end

    it "is disabled by default for non-PSLR parsers" do
      rendered = render_grammar(<<~GRAMMAR)
        %token NUM
        %%
        program: NUM
      GRAMMAR

      expect(rendered).not_to include("yy_lac_check_")
      expect(rendered).not_to include("yy_static_decide")
    end

    it "rejects invalid parse.lac values" do
      grammar = Lrama::Parser.new(<<~GRAMMAR, "lac_test.y").parse
        %define parse.lac sometimes
        %token NUM
        %%
        program: NUM
      GRAMMAR
      grammar.prepare

      expect { grammar.validate! }.to raise_error(/parse\.lac must be "full" or "none"/)
    end
  end
end
