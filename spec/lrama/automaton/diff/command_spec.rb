# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"

RSpec.describe "lrama diff" do
  let(:calc) { sample_path("calc.y") }
  let(:modified) { fixture_path("automaton/calc_mod.y") }

  def run_diff(*args, env: {})
    out, err, status = Open3.capture3(env, RbConfig.ruby, exe_path("lrama"), "diff", *args)
    [out, err, status.exitstatus]
  end

  it "returns success for identical automata and describes changes by default" do
    expect(run_diff("--exit-code", calc, calc)).to match([include("unchanged 18"), "", 0])
    expect(run_diff(calc, modified)).to match([include("added 4"), "", 0])
    expect(run_diff("--exit-code", calc, modified)).to match([include("changed"), "", 1])
  end

  it "counts action-only changes unless --no-actions is given" do
    Dir.mktmpdir do |dir|
      old = File.join(dir, "old.y")
      current = File.join(dir, "new.y")
      File.write(old, "%%\ns: 'x' { before(); };")
      File.write(current, "%%\ns: 'x' { after(); };")
      output = File.join(dir, "report")
      args = ["--exit-code", "-o", output, old, current]
      command = Lrama::Automaton::Diff::Command
      expect { command.new(args).run }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
      expect(File.read(output)).to include("action      changed 1")
      command.new(["--no-actions", *args]).run
      expect(File.read(output)).not_to include("action      changed")
    end
  end

  it "reports a change when rule order changes the winning reduce/reduce action" do
    Dir.mktmpdir do |dir|
      old_path = File.join(dir, "old.y")
      new_path = File.join(dir, "new.y")
      start = "%%\ns: a | 'x' b;\n"
      File.write(old_path, start + "a: 'x'; b: %empty;")
      File.write(new_path, start + "b: %empty; a: 'x';")

      out, err, status = run_diff("--exit-code", old_path, new_path)
      expect(err).to be_empty
      expect(status).to eq(1)
      expect(out).to include("changed 1", "R/R 1 -> 1")
    end
  end

  it "reads UTF-8 snapshots by extension or content in the C locale" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "baseline")
      Lrama::Command.new(["--graph-snapshot=#{path}", "-o", File.join(dir, "calc.c"), calc]).run
      expect(run_diff("--exit-code", path, calc, env: { "LC_ALL" => "C" })).to match([include("unchanged 18"), "", 0])
      File.rename(path, path + ".json")
      expect(run_diff("--new-lr-type=ielr", calc, path + ".json", env: { "LC_ALL" => "C" })).to match([include("unchanged 18"), /NEW.*snapshot/, 0])
    end
  end

  it "preserves binary grammar input when Ruby has a default internal encoding" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "binary.y")
      File.binwrite(path, "/* \xFF */\n%%\nstart: 'a';".b)
      expect(run_diff("--exit-code", path, path, env: { "RUBYOPT" => "-Ebinary:UTF-8" })).to match([include("unchanged"), "", 0])
    end
  end

  %w[json dot html].each do |format|
    it "writes UTF-8 #{format} to stdout and files when Ruby transcodes output to US-ASCII" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "report.#{format}")
        args = ["--format=#{format}", "--exit-code", calc, modified]
        env = { "RUBYOPT" => "-EUS-ASCII:UTF-8" }
        out, err, status = run_diff(*args, env: env)
        expect([err, status]).to eq(["", 1])
        expect(out.force_encoding(Encoding::UTF_8)).to include("•")
        expect(run_diff("-o", path, *args, env: env)).to eq(["", "", 1])
        expect(File.binread(path)).to eq(out.b)
      end
    end
  end

  it "preserves UTF-8 grammar filenames in JSON in the C locale" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "文法.y")
      FileUtils.cp(calc, path)
      out, err, status = run_diff("--format=json", path, path, env: { "LC_ALL" => "C" })
      expect([err, status]).to eq(["", 0])
      expect(JSON.parse(out.force_encoding(Encoding::UTF_8)).dig("old", "meta", "grammar_file")).to eq(path)
    end
  end

  it "reports an unrepresentable grammar filename as an input error" do
    path = "invalid-\xff.y".b
    text = File.binread(calc)
    allow(File).to receive(:binread).and_call_original
    allow(File).to receive(:binread).with(path).and_return(text)
    command = Lrama::Automaton::Diff::Command.new(["--format=json", calc, path])
    expect(command).to receive(:warn).with(include("NEW", "valid UTF-8"))
    expect { command.run }.to raise_error(SystemExit) { |e| expect(e.status).to eq(2) }
  end

  it "reports an unwritable output separately from a difference" do
    Dir.mktmpdir do |dir|
      expect(run_diff("--format=json", "--exit-code", "-o", dir, calc, modified)).to match(["", /lrama diff:/, 2])
    end
    expect(run_diff("--exit-code", calc, modified, env: { "RUBYOPT" => "-EUS-ASCII:UTF-8" })).to match(["", /lrama diff:/, 2])
  end

  it "applies each LR type independently of the grammar directive" do
    path = fixture_path("ielr/merged_lookaheads.y")
    expect(run_diff("--old-lr-type=lalr", "--new-lr-type=ielr", path, path)).to match([include("split 1"), "", 0])
  end

  it "writes the selected report to a file" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "diff.txt")
      expect(run_diff("-o", path, calc, calc)).to eq(["", "", 0])
      expect(File.read(path)).to include("unchanged 18")
    end
  end

  it "emits versioned JSON and limits DOT output to the requested neighborhood" do
    out, err, status = run_diff("-f", "json", calc, modified)
    expect([err, status]).to eq(["", 0])
    expect(JSON.parse(out.force_encoding(Encoding::UTF_8))).to include("format" => "lrama-graph-diff", "format_version" => 1)
    expect(run_diff("--format=dot", "--context=0", calc, calc)).to match([include("digraph diff"), "", 0])
    expect(run_diff("--format=dot", "--context=-1", calc, calc).first).to include("n0 -> n1")
    expect(run_diff("--context=-2", calc, calc)).to match(["", /lrama diff:/, 2])
  end

  it "reports input errors with the side and exits with status 2" do
    expect(run_diff("missing.y", calc)).to match(["", /OLD.*missing.y/, 2])
    expect(run_diff(calc, fixture_path("common/unexpected_token.y"))).to match(["", /NEW.*unexpected_token/, 2])
  end

  it "validates arguments and prints diff-specific help" do
    expect(run_diff("--help")).to match([include("lrama diff [options] OLD NEW"), "", 0])
    expect(run_diff(calc)).to match(["", /OLD NEW/, 2])
    %w[--match=unknown --similarity=2 --old-lr-type=foo -fwrong].each do |option|
      expect(run_diff(option, calc, calc)).to match(["", /lrama diff:/, 2])
    end
  end

  it "passes common defines to both inputs and lets each side override them" do
    expect(run_diff("-Dlr.type=ielr", "--old-define=lr.type=lalr", calc, calc)).to match(
      [include("(lalr, 18 states)", "(ielr, 18 states)"), "", 0]
    )
  end

  it "warns when a side-specific define cannot be applied to a snapshot" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "calc.json")
      Lrama::Command.new(["--graph-snapshot=#{path}", "-o", File::NULL, calc]).run
      out, err, status = run_diff("--exit-code", "--old-define=foo", "--new-define=lr.type=ielr", path, path)
      expect([out, status]).to match([include("unchanged 18"), 0])
      expect(err.lines).to match([/OLD.*--old-define.*snapshot/, /NEW.*--new-define.*snapshot/])
    end
  end
end
