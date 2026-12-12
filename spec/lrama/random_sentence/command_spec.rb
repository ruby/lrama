# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "tempfile"
require "spec_helper"

RSpec.describe "lrama random-sentence" do
  def random_sentence(*options, grammar: fixture_path("random_sentence/nonassoc.y"))
    Open3.capture3(RbConfig.ruby, exe_path("lrama"), "random-sentence", *options, grammar)
  end

  it "prints accepted sentences and reports rejections on stderr" do
    stdout, stderr, status = random_sentence("--length=9", "--count=8", "--seed=7")

    expect(status.exitstatus).to eq(0)
    expect(stdout.lines.size).to eq(8)
    expect(stdout).not_to include("NUM '<' NUM '<' NUM")
    expect(stderr).to match(/\Aseed: 7\ngenerated: (\d+), accepted: 8, rejected: [1-9]\d*\nrejections:\n  state \d+, lookahead '<': \d+\n\z/)
  end

  it "reproduces the output from a seed and keeps rejected sentences on request" do
    first, = random_sentence("--length=9", "--count=8", "--seed=7", "--keep-rejected")
    second, stderr, status = random_sentence("--length=9", "--count=8", "--seed=7", "--keep-rejected")

    expect(status.exitstatus).to eq(0)
    expect(second).to eq(first)
    expect(second.lines.size).to eq(8)
    expect(second).to include("NUM '<' NUM '<' NUM    # rejected\n")
    expect(stderr).to include("generated: 8,")
  end

  it "counts printed sentences separately from accepted sentences at the attempt limit" do
    options = %w[--length=9 --seed=7 --count=8 --max-attempts=8]
    stdout, stderr, status = random_sentence(*options)
    expect(status.exitstatus).to eq(1)
    accepted = stdout.lines.size
    expect(accepted).to be < 8
    counts = "generated: 8, accepted: #{accepted}, rejected: #{8 - accepted}"
    expect(stderr).to include(counts)

    stdout, stderr, status = random_sentence(*options, "--keep-rejected")
    expect(status.exitstatus).to eq(0)
    expect(stdout.lines.size).to eq(8)
    expect(stdout.lines.grep(/# rejected$/).size).to eq(8 - accepted)
    expect(stderr).to include(counts)
  end

  it "prints the chosen seed and returns 1 when attempts run out" do
    stdout, stderr, status = random_sentence("--length=30", "--count=5", "--max-attempts=5", "--no-validate")
    seed = stderr[/\Aseed: (\d+)$/, 1]

    expect(status.exitstatus).to eq(0)
    expect(stdout.lines.size).to eq(5)
    expect(random_sentence("--length=30", "--count=5", "--no-validate", "--seed=#{seed}").first).to eq(stdout)

    _, stderr, status = random_sentence("--length=30", "--count=50", "--max-attempts=3", "--seed=7")
    expect(status.exitstatus).to eq(1)
    expect(stderr).to include("gave up after 3 attempts")
  end

  it "writes empty sentences that lrama interpret accepts" do
    stdout, _, status = random_sentence("--length=0", "--count=3", "--seed=1", grammar: sample_path("calc.y"))
    expect(status.exitstatus).to eq(0)
    expect(stdout).to eq("%empty\n" * 3)

    output, = Open3.capture3(RbConfig.ruby, exe_path("lrama"), "interpret", sample_path("calc.y"), stdin_data: stdout)
    expect(output).to eq("ACCEPT\n" * 3)
  end

  it "labels sentences of another start symbol and skips validation" do
    stdout, stderr, status = random_sentence("--start=expr", "--count=3", "--seed=2", grammar: sample_path("calc.y"))

    expect(status.exitstatus).to eq(0)
    expect(stdout.lines).to all(start_with("expr: "))
    expect(stderr).to include("not validating sentences of expr").and include("generated: 3\n")
  end

  it "spells tokens with a token map" do
    Tempfile.create(["tokens", ".json"]) do |file|
      file.write(JSON.generate("NUM" => %w[1 2]))
      file.flush
      stdout, _, status = random_sentence("--concrete", "--token-map=#{file.path}", "--count=5", "--seed=3")

      expect(status.exitstatus).to eq(0)
      expect(stdout.lines).to all(match(/\A[12]( [<+] [12])*\n\z/))
    end
  end

  it "reports a non-progressing parser table as an input error" do
    Tempfile.create(["cycle", ".y"]) do |file|
      file.write("%start s\n%%\nx: x | 'a' ; s: x ;")
      file.flush
      stdout, stderr, status = random_sentence("--length=1", grammar: file.path)

      expect(status.exitstatus).to eq(2)
      expect(stdout).to be_empty
      expect(stderr).to eq("lrama random-sentence: LR table made no progress at token 2\n")
    end
  end

  it "does not report tokens after an explicit EOF as accepted" do
    Tempfile.create(["eof", ".y"]) do |file|
      file.write("%token EOI 0\n%%\ns: EOI 'a' ;")
      file.flush
      stdout, stderr, status = random_sentence(grammar: file.path)

      expect(status.exitstatus).to eq(2)
      expect(stdout).to be_empty
      expect(stderr).to include("tokens after YYEOF")
    end
  end

  it "reports invalid input with status 2" do
    [
      [["--concrete"], /no spelling for NUM; add them to --token-map/],
      [["--start=NUM"], /NUM is not a nonterminal/],
      [["--start=nope"], /unknown symbol nope/],
      [["--count=-1"], /invalid argument/]
    ].each do |options, message|
      stdout, stderr, status = random_sentence(*options)

      expect(status.exitstatus).to eq(2)
      expect(stdout).to be_empty
      expect(stderr).to match(message)
    end
  end
end
