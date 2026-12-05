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

  it "interprets one token sequence per line and reports matching clauses in priority order" do
    out, err, result = lrama("error-spec", "interpret", "-s", specification, grammar,
                              input: "NUM LF\nNUM '*' '*' NUM LF\nNUM '/' '/' NUM LF\n")
    expect(result).to be_success, err
    expect(out).to include("accepted", "unexpected '*'", "unexpected '/'", "operators clause 1 base=", "operators clause 2")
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
end
