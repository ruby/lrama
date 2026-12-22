# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "tmpdir"

RSpec.describe "Syntax diagnostic coverage commands" do
  around do |example|
    Dir.mktmpdir do |dir|
      @grammar = File.join(dir, "entry.y")
      @spec = File.join(dir, "entry.errors")
      @report = File.join(dir, "coverage.md")
      @parser = File.join(dir, "entry.c")
      File.write(@grammar, "%token KEY END BAD\n%%\nentry: KEY END;\n")
      File.write(@spec, "rule diagnose = parse error\n| @ BAD {}\n")
      example.run
    end
  end

  def lrama(*args, input: "")
    Open3.capture3(RbConfig.ruby, exe_path("lrama"), *args, stdin_data: input)
  end

  it "offers output formatting only for list-errors" do
    out, err, status = lrama("list-errors", "--help")
    expect(status).to be_success, err
    expect(out).to include("Usage: lrama list-errors", "--format", "--sentences", "--strict", "--timeout")

    _, err, status = lrama("check-errors", "--format=json", "-s", @spec, @grammar)
    expect(status.exitstatus).to eq(2)
    expect(err).to include("lrama check-errors:", "--format")
  end

  it "prints replayable token sequences for uncovered errors" do
    json, err, status = lrama("list-errors", "--format=json", "--sentences", "-s", @spec, @grammar)
    expect(status).to be_success, err
    report = JSON.parse(json)
    expect(report.fetch("complete")).to be(true)
    gaps = report.fetch("uncovered")
    expect(gaps.map { |gap| gap.fetch("lookahead") }).not_to include("BAD")
    gap = gaps.find { |item| item.fetch("lookahead") == "YYEOF" && item.fetch("sentence").include?("KEY") }
    expect(gap).not_to be_nil
    out, err, replay = lrama("interpret-error", "-s", @spec, @grammar, input: gap.fetch("sentence").join(" ") + "\n")
    expect(replay).to be_success, err
    expect(out).to include("unexpected YYEOF", "stack: #{gap.fetch('stack').join(' ')}")
    expect(out).not_to include("diagnose clause")
  end

  it "enumerates without a specification and omits unrequested sentences" do
    json, err, status = lrama("list-errors", "--format=json", @grammar)
    expect(status).to be_success, err
    gaps = JSON.parse(json).fetch("uncovered")
    expect(gaps).not_to be_empty
    expect(gaps.first).not_to have_key("sentence")
  end

  it "writes a coverage report and preserves the previous parser when strict generation fails" do
    File.write(@parser, "previous")
    _, err, status = lrama("--error-messages=#{@spec}", "--error-messages-strict", "--error-messages-report=#{@report}", "-o", @parser, @grammar)
    expect(status).not_to be_success
    expect(err).to include("uncovered")
    expect(File.read(@parser)).to eq("previous")
    expect(File.read(@report)).to include("Uncovered", "YYEOF", "KEY")
    File.write(@spec, "rule diagnose = parse error\n| {}\n")
    _, err, status = lrama("--error-messages=#{@spec}", "--error-messages-strict", "--error-messages-report=#{@report}", "-o", @parser, @grammar)
    expect(status).to be_success, err
    expect(File.read(@parser)).to include("yysyntax_diagnostic_diagnose")
  end

  it "keeps reports and strict failures under -Wnone" do
    args = ["-Wnone", "--error-messages=#{@spec}", "--error-messages-report=#{@report}", "-o", @parser, @grammar]
    _, err, status = lrama(*args)
    expect(status).to be_success
    expect(err).to be_empty
    expect(File.read(@report)).to include("Uncovered", "YYEOF")

    _, err, status = lrama("--error-messages-strict", *args)
    expect(status).not_to be_success
    expect(err).to include("uncovered")
  end

  it "identifies a redundant clause and the earlier clause that covers it" do
    File.write(@spec, "rule diagnose = parse error\n| {}\n| @ BAD {}\n")
    json, err, status = lrama("list-errors", "--format=json", "-s", @spec, @grammar)
    expect(status).to be_success, err
    expect(JSON.parse(json).fetch("redundant")).to include(include("rule" => "diagnose", "clause" => 2, "covered_by" => [1]))
    _, err, status = lrama("check-errors", "--strict", "-s", @spec, @grammar)
    expect(status).not_to be_success
    expect(err).to include("redundant")
  end

  it "counts ignored clauses when it numbers the remaining ones" do
    File.write(@spec, "rule diagnose = parse error\n| BAD {.}\n| {}\n| KEY {}\n")
    json, err, status = lrama("list-errors", "--format=json", "-s", @spec, @grammar)
    expect(status).to be_success, err
    expect(JSON.parse(json).fetch("redundant")).to include(include("clause" => 3, "line" => 4, "covered_by" => [2]))
  end

  it "rejects a report path shared with its inputs or parser output before writing either file" do
    File.write(@parser, "previous")
    [@parser, @grammar, @spec].each do |path|
      original = File.binread(path)
      _, err, status = lrama("--error-messages=#{@spec}", "--error-messages-report=#{path}", "-o", @parser, @grammar)
      expect(status).not_to be_success
      expect(err).to include("--error-messages-report")
      expect(File.binread(path)).to eq(original)
    end
  end

  it "distinguishes a timed-out search from a proof of coverage" do
    json, err, status = lrama("list-errors", "--format=json", "--timeout=0", @grammar)
    expect(status).to be_success, err
    expect(JSON.parse(json).fetch("complete")).to be(false)
    _, err, status = lrama("check-errors", "--strict", "--timeout=0", "-s", @spec, @grammar)
    expect(status).not_to be_success
    expect(err).to include("incomplete")
  end

  it "applies the coverage timeout during generation before writing the parser" do
    File.write(@spec, "rule diagnose = parse error\n| {}\n")
    args = ["--error-messages=#{@spec}", "--error-messages-report=#{@report}",
            "--error-messages-strict", "-o", @parser, @grammar]
    _, err, status = lrama("--timeout=0", *args)
    expect(status).not_to be_success
    expect(err).to include("incomplete")
    expect(File.exist?(@parser)).to be(false)

    _, err, status = lrama("--timeout=unlimited", *args)
    expect(status).to be_success, err
    expect(File.read(@report)).to include("Analysis complete.")
    expect(File.exist?(@parser)).to be(true)
    _, err, status = lrama("check-errors", "--strict", "--timeout=unlimited", "-s", @spec, @grammar)
    expect(status).to be_success, err
  end

  it "rejects invalid timeouts and timeouts without coverage analysis" do
    ["-1", "1e999", "unknown"].each do |value|
      _, err, status = lrama("--timeout=#{value}", "--error-messages=#{@spec}", "--error-messages-strict", @grammar)
      expect(status).not_to be_success
      expect(err).to include("--timeout")
    end
    _, err, status = lrama("--timeout=10", "-o", @parser, @grammar)
    expect(status).not_to be_success
    expect(err).to include("--timeout requires")
  end

  it "stops quietly when the reader closes the output pipe" do
    script = <<~'RUBY'
      reader, $stdout = IO.pipe
      reader.close
      $stdout.sync = true
      load ARGV.shift
    RUBY
    _, err, status = Open3.capture3(RbConfig.ruby, "-e", script, exe_path("lrama"), "list-errors", @grammar)
    expect(status).to be_success, err
    expect(err).to be_empty
  end

  it "detects report aliases before creating the parser" do
    skip "creating symlinks requires privileges on Windows" if windows?
    dir = File.dirname(@parser)
    File.symlink(dir, File.join(dir, "linked"))
    dangling = File.join(dir, "report-link")
    File.symlink(@parser, dangling)
    [File.join(dir, "linked", File.basename(@parser)), dangling].each do |path|
      _, err, status = lrama("--error-messages=#{@spec}", "--error-messages-report=#{path}", "-o", @parser, @grammar)
      expect(status).not_to be_success
      expect(err).to include("--error-messages-report")
      expect(File.exist?(@parser)).to be(false)
    end
  end
end
