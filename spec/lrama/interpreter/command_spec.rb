# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "tempfile"
require "spec_helper"

RSpec.describe "lrama interpret" do
  def interpret(*options, input: "", grammar: sample_path("calc.y"), file: nil)
    args = [RbConfig.ruby, exe_path("lrama"), "interpret", *options, grammar, file].compact
    Open3.capture3(*args, stdin_data: input)
  end

  it "prints a CST with precedence and reports the unexpected token and stack on stdin" do
    input = "  # calculator\n\nlist: NUM '+' NUM '*' NUM LF\nNUM '+' '+' LF\n"
    stdout, stderr, status = interpret("--show-cst", input: input)

    expect(status.exitstatus).to eq(0)
    expect(stderr).to be_empty
    expect(stdout).to eq(<<~OUTPUT)
      ACCEPT
      [list: [list:] [expr: [expr: NUM] '+' [expr: [expr: NUM] '*' [expr: NUM]]] LF]
      REJECT at token 3: unexpected '+'
        stack: 0 1 6 9
        expected: NUM '('
    OUTPUT
  end

  it "writes JSON Lines from a sentence file and sends trace output to stderr" do
    Tempfile.create("sentences") do |file|
      file.write("NUM LF\nNUM '+' '+' LF\n")
      file.flush
      stdout, stderr, status = interpret("-Dlr.type=ielr", "--format=json", "--show-cst", "--trace", file: file.path)

      expect(status.exitstatus).to eq(0)
      accept, reject = stdout.lines.map { |line| JSON.parse(line) }
      expect(accept).to include("line" => 1, "outcome" => "accept", "cst" => include("symbol" => "list"))
      expect(reject).to include("line" => 2, "outcome" => "reject", "position" => 3, "lookahead" => "'+'")
      expect(stderr).to match(/state \d+: shift NUM -> \d+/)
      expect(stderr).to match(/state \d+: reduce expr: NUM -> goto \d+/)
    end
  end

  it "reports unknown token spellings with the source line and status 2" do
    stdout, stderr, status = interpret(input: "# first line\nNUN LF\n")

    expect(status.exitstatus).to eq(2)
    expect(stdout).to be_empty
    expect(stderr).to match(/lrama interpret: line 2: unknown token.*NUN.*NUM/)
  end

  it "reports invalid options and invalid grammars with status 2" do
    _, stderr, status = interpret("--format=xml")
    expect(status.exitstatus).to eq(2)
    expect(stderr).to include("invalid argument")

    Tempfile.create(["invalid", ".y"]) do |file|
      file.write("%%\nnot-a-rule")
      file.flush
      _, stderr, status = interpret(grammar: file.path)
      expect(status.exitstatus).to eq(2)
      expect(stderr).to include(file.path)
    end
  end

  it "reports incomplete input only with --no-eof" do
    input = "NUM '+' LF\nNUM '+'\nNUM LF\n"
    stdout, stderr, status = interpret("--no-eof", input: input)

    expect(status.exitstatus).to eq(0)
    expect(stderr).to be_empty
    expect(stdout.lines.grep(/^[A-Z]/)).to eq(["REJECT at token 3: unexpected LF\n", "INCOMPLETE\n", "ACCEPT\n"])
  end

  it "checks all three outcomes with --assert" do
    input = "+ NUM LF\n- NUM '+' '+' LF\n~ NUM '+'\n"
    stdout, stderr, status = interpret("--assert", "--no-eof", input: input)

    expect(status.exitstatus).to eq(0)
    expect(stderr).to be_empty
    expect(stdout).to eq("3 sentences, 3 passed, 0 failed\n")
  end

  it "prints only accepted trees and the summary in text assertion mode" do
    stdout, stderr, status = interpret("--assert", "--show-cst", input: "+ NUM LF\n- NUM '+' '+' LF\n")

    expect(status.exitstatus).to eq(0)
    expect(stderr).to be_empty
    expect(stdout).to eq("ACCEPT\n[list: [list:] [expr: NUM] LF]\n2 sentences, 2 passed, 0 failed\n")
  end

  it "reports assertion mismatches with the source line and status 1" do
    stdout, stderr, status = interpret("--assert", input: "# expectations\n+ NUM '+' '+' LF\n+ NUM LF\n")

    expect(status.exitstatus).to eq(1)
    expect(stderr).to be_empty
    expect(stdout).to eq("line 2: expected ACCEPT, got REJECT\n2 sentences, 1 passed, 1 failed\n")
  end

  it "reports a missing expectation marker as invalid input" do
    _, stderr, status = interpret("--assert", input: "NUM LF\n")

    expect(status.exitstatus).to eq(2)
    expect(stderr).to include("line 1: expected +, -, or ~")
  end

  it "keeps assertion diagnostics separate from the JSON Lines" do
    stdout, stderr, status = interpret("--format=json", "--assert", "--no-eof", input: "~ NUM '+'\n- NUM LF\n")

    expect(status.exitstatus).to eq(1)
    expect(stdout.lines.map { |line| JSON.parse(line) }).to eq([
      { "line" => 1, "outcome" => "incomplete" },
      { "line" => 2, "outcome" => "accept" }
    ])
    expect(stderr).to eq("line 2: expected REJECT, got ACCEPT\n2 sentences, 1 passed, 1 failed\n")
  end

  it "reads UTF-8 aliases under a US-ASCII default encoding" do
    Tempfile.create(["alias", ".y"]) do |file|
      file.write("%token WORD \"été\"\n%%\ninput: WORD;\n")
      file.flush
      stdout, stderr, status = Open3.capture3(
        RbConfig.ruby, "-EUS-ASCII", exe_path("lrama"), "interpret", "--format=json", file.path,
        stdin_data: "\"été\"\n"
      )

      expect(status.exitstatus).to eq(0), stderr
      expect(JSON.parse(stdout)).to include("outcome" => "accept")
    end
  end
end
