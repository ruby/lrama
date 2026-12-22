# frozen_string_literal: true

require_relative "differential"
require "open3"

RSpec.describe IELRDifferential do
  around do |example|
    Dir.mktmpdir("ielr differential ") do |directory|
      @directory = directory
      example.run
    end
  end

  def capture(name, source, timeout: 5, **options)
    checkout = File.join(@directory, name)
    FileUtils.mkdir_p(File.join(checkout, "exe"))
    File.write(File.join(checkout, "exe/lrama"), source)
    described_class.capture(checkout, "%%\nstart: 'a';\n", File.join(@directory, "#{name} output"), timeout: timeout, **options)
  end

  let(:source) do
    <<~'RUBY'
      File.binwrite("parser.c", "#line 1 #{File.expand_path('grammar.y').inspect}\n")
      File.binwrite("parser.output", "State 0\n")
      $stderr.binmode
      warn "#{__FILE__}: warning"
    RUBY
  end

  it "normalizes checkout and output paths without changing other bytes" do
    baseline = capture("baseline", source)
    candidate = capture("candidate", source)

    expect(baseline).to eq(candidate)
    expect(baseline.fetch("parser.c")).to eq("#line 1 \"<output>/grammar.y\"\n")
    expect(baseline.fetch("stderr")).to eq("<checkout>/exe/lrama: warning\n")
    expect(baseline.fetch("status")).to eq("exit 0\n")
  end

  it "includes time-dependent counterexample searches only when requested" do
    source = 'File.binwrite("parser.output", ARGV.find { |arg| arg.start_with?("--report=") })'
    baseline = capture("baseline", source)
    expect(baseline.fetch("parser.output")).to eq("--report=states,itemsets,lookaheads,solved,rules,terms,verbose,ielr")

    candidate = capture("candidate", source, counterexamples: true)
    expect(candidate.fetch("parser.output")).to eq("--report=all")
  end

  {
    "parser.c" => 'File.write("parser.c", "changed\n")',
    "parser.output" => 'File.write("parser.output", "changed\n")',
    "stderr" => 'warn "changed"',
    "status" => 'exit 1',
  }.each do |artifact, change|
    it "detects a change in #{artifact}" do
      baseline = capture("baseline", source)
      candidate = capture("candidate", "#{source}\n#{change}\n")

      expect(described_class.differences(baseline, candidate)).to eq([artifact])
    end
  end

  it "distinguishes missing output from an empty file after a failure" do
    baseline = capture("baseline", 'exit 1')
    candidate = capture("candidate", 'File.write("parser.c", ""); exit 1')

    expect(baseline.fetch("parser.c")).to be_nil
    expect(described_class.differences(baseline, candidate)).to eq(["parser.c"])
  end

  it "keeps matching nonzero exits visible" do
    baseline = capture("baseline", 'warn "known failure"; exit 1')
    candidate = capture("candidate", 'warn "known failure"; exit 1')

    expect(described_class.differences(baseline, candidate)).to be_empty
    expect(baseline.fetch("status")).to eq("exit 1\n")
  end

  it "does not treat two timeouts as matching results" do
    baseline = capture("baseline", "sleep 30", timeout: 0.1)
    candidate = capture("candidate", "sleep 30", timeout: 0.1)

    expect(described_class.differences(baseline, candidate)).to include("status")
    expect(baseline.fetch("status")).to eq("timeout\n")
  end

  it "does not treat two signal terminations as matching results" do
    skip "Signal status is not available on Windows" if windows?
    baseline = capture("baseline", 'Process.kill("KILL", Process.pid)')
    candidate = capture("candidate", 'Process.kill("KILL", Process.pid)')

    expect(described_class.differences(baseline, candidate)).to include("status")
    expect(baseline.fetch("status")).to eq("signal 9\n")
  end

  it "does not inherit Ruby load-path overrides from the harness process" do
    rubyopt, rubylib = ENV.values_at("RUBYOPT", "RUBYLIB")
    File.write(File.join(@directory, "poison.rb"), "abort 'wrong library'\n")
    ENV["RUBYOPT"] = "-rpoison"
    ENV["RUBYLIB"] = @directory

    expect(capture("baseline", source).fetch("status")).to eq("exit 0\n")
  ensure
    ENV["RUBYOPT"], ENV["RUBYLIB"] = rubyopt, rubylib
  end

  it "compares committed revisions, preserves differences, and ignores uncommitted edits" do
    repository = File.join(@directory, "repository")
    FileUtils.mkdir_p(File.join(repository, "exe"))
    git = lambda do |*args|
      output, status = Open3.capture2e("git", "-C", repository, *args)
      raise output unless status.success?
      output.strip
    end
    # The generator is a stub, so that more grammars show nothing new. The second one has no reference.
    paths = %w[annotation_cycle.y corpus/c15_unit_rules.y].map { |name| fixture_path("ielr/#{name}") }
    allow(IELRVerify::Inputs).to receive(:default_paths).and_return(paths)
    git.call("init")
    git.call("config", "user.name", "IELR test")
    git.call("config", "user.email", "ielr@example.invalid")
    File.write(File.join(repository, "exe/lrama"), source)
    git.call("add", ".")
    git.call("-c", "commit.gpgsign=false", "commit", "-m", "Baseline")
    baseline = git.call("rev-parse", "HEAD")
    File.write(File.join(repository, "exe/lrama"), "#{source}\nFile.write('parser.output', 'changed')\n")
    git.call("add", ".")
    git.call("-c", "commit.gpgsign=false", "commit", "-m", "Change report")
    File.write(File.join(repository, "exe/lrama"), "raise 'uncommitted'\n")

    result = nil
    expect {
      result = described_class.main([baseline, "--count=0", "--counterexamples"], repository: repository)
    }.to output(/DIFF .*parser.output.*\n.*[1-9]\d* differences/m).to_stdout
    expect(result).to eq(1)
    saved = Dir[File.join(Dir.tmpdir, "lrama-ielr-*", "fixture-*", "candidate", "parser.output")]
    expect(saved).not_to be_empty
    expect(saved.any? { |path| File.read(path) == "changed" }).to be(true)

    expect {
      result = described_class.main([baseline, baseline, "--count=0"], repository: repository)
    }.to output(/0 differences/).to_stdout
    expect(result).to eq(0)
    expect(File.read(File.join(repository, "exe/lrama"))).to eq("raise 'uncommitted'\n")
  end

  describe "with a worker for many grammars" do
    def generate(checkout, texts, **options)
      directories = texts.each_index.map { |index| File.join(@directory, "#{File.basename(checkout)}-#{options.size}-#{index}") }
      directories.zip(texts) do |directory, text|
        Dir.mkdir(directory)
        File.binwrite(File.join(directory, "grammar.y"), text)
      end
      IELRWorker.generate(checkout, directories, **options).values
    end

    it "generates the same files as one process per grammar" do
      root = IELRVerify::Inputs::ROOT
      texts = IELRVerify::Inputs.corpus_paths.first(3).map { |path| "%define lr.type ielr\n#{File.read(path)}" } << "%%\nstart: undefined;\n"
      together = generate(root, texts, timeout: 30, reports: described_class::REPORTS)
      alone = texts.each_with_index.map { |text, index| described_class.capture(root, text, File.join(@directory, "alone-#{index}"), timeout: 30) }

      expect(together).to eq(alone)
      expect(together.map { |artifacts| artifacts.fetch("status") }).to eq(["exit 0\n"] * 3 + ["exit 1\n"])
    end

    it "finds the grammar which does not end and keeps the results of the others" do
      checkout = File.join(@directory, "endless")
      program = 'loop {} if File.read("grammar.y").include?("endless"); File.write("parser.c", File.read("grammar.y"))'
      %w[exe lib].each { |name| FileUtils.mkdir_p(File.join(checkout, name)) }
      File.write(File.join(checkout, "exe/lrama"), program)
      File.write(File.join(checkout, "lib/lrama.rb"), "module Lrama; Command = Struct.new(:arguments) { def run; #{program}; end }; end")
      results = generate(checkout, %w[first endless last], timeout: 2)

      expect(results.map { |artifacts| artifacts.fetch("status") }).to eq(["exit 0\n", "timeout\n", "exit 0\n"])
      expect(results.map { |artifacts| artifacts.fetch("parser.c") }).to eq(["first", nil, "last"])
    end
  end

  describe "with verdicts" do
    before do
      # These examples need no more grammars than the ones which they give.
      allow(IELRVerify::Inputs).to receive(:default_paths).and_return([])
      @repository = File.join(@directory, "repository")
      Dir.mkdir(@repository)
      %w[exe lib template].each { |name| FileUtils.cp_r(File.join(IELRVerify::Inputs::ROOT, name), @repository) }
      git("init", "--quiet")
      git("config", "user.name", "IELR test")
      git("config", "user.email", "ielr@example.invalid")
      git("add", ".")
      git("-c", "commit.gpgsign=false", "commit", "--quiet", "-m", "Working tree")
    end

    def git(*args)
      output, status = Open3.capture2e("git", "-C", @repository, *args)
      raise output unless status.success?
      output
    end

    def run(*args)
      grammar = File.join(IELRVerify::Inputs::CORPUS, "c01_basic.y")
      paths = %w[report.md report.json].map { |name| File.join(@directory, name) }
      result = nil
      expect {
        result = described_class.main(["HEAD", "WORKTREE", "--count=0", "--grammar=#{grammar}", "--report-md=#{paths[0]}",
                                       "--report-json=#{paths[1]}", *args], repository: @repository)
      }.to output(/1 grammars/).to_stdout
      [result, File.read(paths[0]), JSON.parse(File.read(paths[1]))]
    end

    it "judges the uncommitted change of a tracked file and explains a regression" do
      expect(run[0]).to eq(0)

      File.open(File.join(@repository, "lib/lrama.rb"), "a") do |file|
        file.puts("class Lrama::States::Splitter", "  def split", "    false", "  end", "end")
      end
      status = git("status", "--porcelain")
      result, markdown, json = run("--allow=TEXT_ONLY,CHANGED_PROVED,FIXED,RENUMBERED")

      expect(result).to eq(1)
      expect(git("status", "--porcelain")).to eq(status)
      expect(json.keys.first(2)).to eq(%w[format format_version])
      expect(json["counts"]).to eq("REGRESSION" => 1)
      expect(json["grammars"]).to match([a_hash_including("name" => "c01_basic", "witness" => %w[a c e], "states" => { "base" => 15, "target" => 14, "canonical" => 15 })])
      expect(markdown).to include("| REGRESSION | 1 |", "- BASE: shift `a`, shift `c`, reduce `B: c`, shift `e`, reduce `S: a B e`, shift `$end`, **accept**",
                                  "- TARGET: shift `a`, shift `c`, reduce `A: c`, **reject**", "states      15 -> 14")
    end

    it "ignores a file whose time changed but not its content" do
      path = File.join(@repository, "lib/lrama.rb")
      File.utime(Time.at(0), Time.at(0), path)

      expect(described_class.resolve(@repository, "WORKTREE")).to eq("HEAD")
    end

    it "passes changes of text only when they are allowed" do
      template = File.join(@repository, "template/bison/yacc.c")
      File.write(template, File.read(template) + "/* changed */\n")

      expect(run[0]).to eq(1)
      expect(run("--allow=TEXT_ONLY")[0]).to eq(0)
    end
  end

  it "does not allow a wrong or unproved parser to pass" do
    %w[REGRESSION STILL_BROKEN CHANGED_UNPROVED UNKNOWN].each do |verdict|
      result = nil
      expect { result = described_class.main(["HEAD", "--allow=#{verdict}"]) }.to output(/error: --allow does not accept #{verdict}/).to_stderr
      expect(result).to eq(2)
    end
  end

  it "rejects invalid arguments and unknown revisions" do
    [["HEAD", "--count=-1"], ["HEAD", "--timeout=0"], ["unknown-ielr-revision", "--count=0"]].each do |args|
      result = nil
      expect { result = described_class.main(args) }.to output(/error:/).to_stderr
      expect(result).to eq(2)
    end
  end
end
