# frozen_string_literal: true

require "open3"
require "rbconfig"
require "tmpdir"

RSpec.describe "Error specification commands" do
  let(:grammar) { sample_path("calc.y") }
  let(:specification) { sample_path("calc.errors") }

  def lrama(*args, input: "", env: {})
    Open3.capture3(env, RbConfig.ruby, exe_path("lrama"), *args, stdin_data: input)
  end

  def build_calculator(dir, spec, compiler = ENV.fetch("COMPILER", "cc"))
    source = File.join(dir, compiler.include?("++") ? "calc.cpp" : "calc.c")
    exe = File.join(dir, "calc")
    _, err, result = lrama("--error-spec=#{spec}", "-o", source, grammar)
    expect(result).to be_success, err
    _, err, result = Open3.capture3(compiler, "-Werror", source, "-o", exe)
    expect(result).to be_success, err
    exe
  end

  it "uses the calculator's binary operators to diagnose doubled operators" do
    Dir.mktmpdir do |dir|
      exe = build_calculator(dir, specification)
      expect(Open3.capture3(exe, stdin_data: "2+3\n")[0]).to include("=> 5")
      expect(Open3.capture3(exe, stdin_data: "(3+4)**2\n")[1]).to eq("cannot raise 7 to a power with '**'\n")
      expect(Open3.capture3(exe, stdin_data: "9//2\n")[1]).to eq("use a single '/' for integer division\n")
      expect(Open3.capture3(exe, stdin_data: "1 2\n")[1]).to include("syntax error, unexpected NUM")
    end
  end

  it "interprets one token sequence per line and reports matching clauses in priority order" do
    out, err, result = lrama("error-spec", "interpret", "-s", specification, grammar,
                              input: "NUM LF\nNUM '*' '*' NUM LF\nNUM '/' '/' NUM LF\n")
    expect(result).to be_success, err
    expect(out).to include("accepted", "unexpected '*'", "unexpected '/'", "operators clause 1 base=", "operators clause 2")
  end

  it "diagnoses an unknown symbol before writing the parser" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "bad.errors")
      c = File.join(dir, "parser.c")
      File.write(path, "rule message = parse error | NO_SUCH_TOKEN {}")
      File.write(c, "original")
      _, err, result = lrama("--error-spec=#{path}", "-o", c, grammar)
      expect(result).not_to be_success
      expect(err).to include(path, "NO_SUCH_TOKEN")
      expect(File.read(c)).to eq("original")
    end
  end

  it "checks action captures in every alternative without generating C" do
    Dir.mktmpdir do |dir|
      spec = File.join(dir, "captures.errors")
      File.write(spec, 'rule message = parse error | (x=NUM | LF) { use($x); }')
      _, err, result = lrama("error-spec", "check", "-Dlr.type=ielr", "-s", spec, grammar)
      expect(result.exitstatus).to eq(2)
      expect(err).to include(spec, "capture x")
    end
  end

  it "resolves a parameterized start symbol using its grammar spelling" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "options.y")
      spec = File.join(dir, "options.errors")
      File.write(path, "%start option_C\n%token C\n%%\nstart: option(C);\n")
      File.write(spec, "rule diagnose = parse error (option(C)) | {}")
      _, err, result = lrama("error-spec", "check", "-s", spec, path)
      expect(result).to be_success, err
    end
  end

  it "lets a custom location macro refer to grammar variables when spanning a reduction" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "locations.errors")
      File.write(path, <<~'SPEC')
        %{
        static const int first[] = {10};
        #undef YYLLOC_DEFAULT
        #define YYLLOC_DEFAULT(C, R, N) do { (C) = (R)[(N) != 0]; (C).first_column += first[0]; } while (0)
        %}
        rule diagnose = parse error
        | span=[width] { printf("%d\n", @span.first_column); }
      SPEC
      compiler = ENV.fetch("COMPILER", "cc")
      source = File.join(dir, compiler.include?("++") ? "format.cpp" : "format.c")
      exe = File.join(dir, "format")
      _, err, result = lrama("--error-spec=#{path}", "-o", source, fixture_path("error_spec/format.y"))
      expect(result).to be_success, err
      _, err, result = Open3.capture3(compiler, "-Werror", source, "-o", exe)
      expect(result).to be_success, err
      expect(Open3.capture3(exe, stdin_data: "%2!\n")[0]).to eq("12\n")
    end
  end

  it "lets an action call a later rule with a C parameter and a typed value capture" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "match.errors")
      File.write(path, <<~'SPEC')
        %{ typedef int Offset; %}
        rule diagnose = parse error
        | { return yyerror_spec_match(yyctx, 10); }
        rule match(Offset offset) = parse error (list)
        | last=NUM @ NUM { fprintf(stderr, "previous plus offset = %d\n", $last + offset); }
        rule empty(void) = parse error
        | {}
        %{
        static int yyreport_syntax_error(const yypcontext_t *ctx)
        {
          return yyerror_spec_diagnose(ctx) < 0 ? YYENOMEM : 0;
        }
        %}
      SPEC
      exe = build_calculator(dir, path)
      expect(Open3.capture3(exe, stdin_data: "21 9\n")[1]).to eq("previous plus offset = 31\n")
    end
  end

  it "calls a later C++ rule with its default arguments" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "defaults.errors")
      File.write(path, <<~'SPEC')
        %{
        template <class T, int n> struct Constant { static const T value = n; };
        #define DEFAULT_ENABLED = 1 < 2
        %}
        rule diagnose = parse error
        | { return ::yyerror_spec_report(yyctx); }
        rule report(bool enabled DEFAULT_ENABLED, Constant<int, 10> offset = Constant<int, 10>(), ...) = parse error
        | { if (enabled) fprintf(stderr, "%d\n", offset.value); }
        %{
        static int yyreport_syntax_error(const yypcontext_t *ctx)
        {
          int (*report)(const yypcontext_t *, bool, Constant<int, 10>, ...) = &yyerror_spec_report;
          YY_USE(report);
          return yyerror_spec_diagnose(ctx) < 0 ? YYENOMEM : 0;
        }
        %}
      SPEC
      exe = build_calculator(dir, path, ENV.fetch("CXX", "c++"))
      expect(Open3.capture3(exe, stdin_data: "21 9\n")[1]).to eq("10\n")
    end
  end

  it "selects the shortest guarded alternative in each clause, breaking ties in source order" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "alternatives.errors")
      File.write(path, <<~'SPEC')
        rule diagnose = parse error
        | x=_; _ @ BAD | x=_ @ BAD, YYEOF { printf("%d\n", @x.first_column); }
        | x=_; _ @ '-' | _; x=_ @ '-' { printf("%d\n", @x.first_column); }
      SPEC
      grammar_path = fixture_path("error_spec/format.y")
      c = File.join(dir, "format.c")
      exe = File.join(dir, "format")
      _, err, result = lrama("--error-spec=#{path}", "-o", c, grammar_path)
      expect(result).to be_success, err
      _, err, result = Open3.capture3(ENV.fetch("COMPILER", "cc"), c, "-o", exe)
      expect(result).to be_success, err
      expect(Open3.capture3(exe, stdin_data: "%2!\n%2-\n").first).to eq("2\n1\n")

      out, err, result = lrama("error-spec", "interpret", "-s", path, grammar_path, input: "'%' DIGIT BAD\n'%' DIGIT '-'\n")
      expect(result).to be_success, err
      expect(out.lines.grep(/clause/)).to eq(["diagnose clause 1 x=2..2\n", "diagnose clause 2 x=1..1\n"])
    end
  end

  it "interprets grammar tokens without an error specification" do
    out, err, result = lrama("error-spec", "interpret", grammar, input: "NUM '+' LF\n")
    expect(result).to be_success, err
    expect(out).to include("unexpected LF", "stack:")
    expect(out).not_to include("clause")
  end

  it "accepts options after the subcommand in POSIX mode" do
    _, err, result = lrama("error-spec", "check", "-s", specification, grammar, env: {"POSIXLY_CORRECT" => "1"})
    expect(result).to be_success, err
  end

  it "checks the grammar's expected conflict count" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "unambiguous.y")
      spec = File.join(dir, "unambiguous.errors")
      File.write(path, "%expect 1\n%%\nstart: 'x';\n")
      File.write(spec, "rule diagnose = parse error | {}")
      _, err, result = lrama("error-spec", "check", "-s", spec, path)
      expect(result).not_to be_success
      expect(err).to include("shift/reduce conflicts: 0 found, 1 expected")
    end
  end

  it "reports a scanner error instead of matching syntax error rules for the reserved token" do
    %w[YYerror error].each do |token|
      out, err, result = lrama("error-spec", "interpret", "-s", specification, grammar, input: "NUM #{token}\n")
      expect(result).not_to be_success
      expect(err).to include("token 2", "scanner error")
      expect(out).to be_empty
    end
  end

  it "shares C labels and static storage across alternatives with different capture layouts" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "labels.errors")
      File.write(path, <<~'SPEC')
        rule diagnose = parse error
        | x='%'; y=DIGIT @ BAD
        | y='%'; x=DIGIT @ '-'
        | x='%'; y=[width] @ YYEOF
          { static int count; goto diagnosed; diagnosed:
            printf("%d %d %d %d..%d\n", ++count, $x, @x.first_column, @y.first_column, @y.last_column); }
      SPEC
      grammar_path = fixture_path("error_spec/format.y")
      c = File.join(dir, "format.c")
      exe = File.join(dir, "format")
      _, err, result = lrama("--error-spec=#{path}", "-o", c, grammar_path)
      expect(result).to be_success, err
      _, err, result = Open3.capture3(ENV.fetch("COMPILER", "cc"), c, "-o", exe)
      expect(result).to be_success, err
      expect(Open3.capture3(exe, stdin_data: "%2!\n%2-\n%24\n").first).to eq(
        "1 37 1 2..3\n2 2 2 1..2\n3 37 1 2..4\n"
      )
    end
  end
end
