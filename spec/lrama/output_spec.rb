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

  describe "#user_actions" do
    it "renders the default value of a rule called at the start of a line" do
      grammar = Lrama::Pipeline.new.build_grammar("%token A\n%%\nstart:\noption(A)\n;\n", "column.y")
      context = Lrama::Context.new(Lrama::Pipeline.new.compute_states(grammar))
      output = described_class.new(
        out: StringIO.new, output_file_path: "column.c", template_name: "bison/yacc.c",
        grammar_file_path: "column.y", context: context, grammar: grammar
      )

      expect(output.user_actions).to match(/#line 4 "column\.y"\n\{ \{ static YYSTYPE yyzero; yyval = yyzero; \} \}/)
    end

    let(:text) do
      <<~GRAMMAR
        %token A
        %rule %inline helper(X): X { inner(); };
        %%
        start: helper(A) { outer(); };
      GRAMMAR
    end

    it "restores the caller's line after the inline action" do
      expect(output.user_actions).to match(/#line 2\n[^\n]*inner\(\);.*#line 4\n[^\n]*outer\(\);/m)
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
end
