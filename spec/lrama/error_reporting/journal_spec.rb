# frozen_string_literal: true

require "open3"
require "lrama/error_reporting/simulator"

RSpec.describe "Syntax diagnostic stack recording" do
  let(:path) { fixture_path("error_reporting/journal.y") }
  let(:pipeline) { Lrama::Pipeline.new }
  let(:grammar) { pipeline.build_grammar(File.read(path), path) }
  let(:context) { Lrama::Context.new(pipeline.compute_states(grammar)) }
  let(:simulator) { Lrama::ErrorReporting::Simulator.new(context, grammar) }
  let(:tokens) { grammar.terms.each_with_object({}) { |term, numbers| numbers[term.name] = term.number } }

  def with_parser(*flags, snapshot_aliases: false)
    Dir.mktmpdir do |dir|
      compiler = ENV["COMPILER"] || "cc"
      source = File.join(dir, compiler.include?("++") ? "journal.cpp" : "journal.c")
      binary = File.join(dir, "journal")
      grammar.define["parse.error.snapshot-aliases"] = "true" if snapshot_aliases
      program = double(shifted_state_only?: false, needs_values?: true, needs_locations?: true, render: "")
      File.open(source, "w") do |out|
        Lrama::Output.new(out: out, output_file_path: source, template_name: "bison/yacc.c",
                          grammar_file_path: path, grammar: grammar, context: context, error_reporting: program).render
      end
      expect(File.read(source).include?("yyaliases")).to eq(snapshot_aliases)
      _, err, status = Open3.capture3(compiler, *flags, source, "-o", binary)
      expect(status.success?).to be(true), err
      yield binary
    end
  end

  def simulate(input)
    names = { "a" => "A", "!" => "BAD" }
    simulator.parse(input.chars.map { |c| tokens.fetch(names.fetch(c) { "'#{c}'" }) })
  end

  it "restores shifted states, values and locations across reductions, relocation and recovery" do
    with_parser do |binary|
      nested = "(" * 12 + "a" + ")" * 12
      out, err, status = Open3.capture3(binary, nested + "!;a!;")
      expect(status.success?).to be(true), err
      first = simulate(nested + "!").stack
      second = simulate("a!").stack
      bad = tokens.fetch("BAD")
      expect(out.lines.map(&:chomp)).to eq(["#{first.join(',')}/#{bad} 34:25", "#{second.join(',')}/#{bad} 37:28"])
    end
  end

  it "preserves values and locations written by midrule and empty-rule actions" do
    with_parser do |binary|
      out, err, status = Open3.capture3(binary, stdin_data: "<a!;\n{a!;\n")
      expect(status.success?).to be(true), err
      expect(out.lines.grep(/\//).map { |line| line.split.last }).to eq(["11:2", "11:2"])
    end
  end

  it "takes a fresh snapshot of a live frame whose address an earlier action retained" do
    with_parser("-DYYINITDEPTH=64", "-DTEST_FRAME_OFFSET=2", snapshot_aliases: true) do |binary|
      out, err, status = Open3.capture3(binary, "va+!;")
      expect(status.success?).to be(true), err
      expect(out.split.last).to eq("12:3")
    end
  end

  it "agrees with the simulator on the first error in 10,000 mutated inputs" do
    # Distinct nesting paths reach distinct stacks. Insert, replace or delete the innermost token.
    paths = (0...2**14).to_a.sample(10_000, random: Random.new(672))
    inputs = paths.each_with_index.map do |path_bits, index|
      opens = Array.new(14) { |bit| path_bits[bit].zero? ? "(" : "[" }.join
      closes = opens.reverse.tr("([", ")]")
      opens + ["a!", "!", ""][index % 3] + closes + "b;"
    end

    with_parser do |binary|
      out, err, status = Open3.capture3(binary, stdin_data: inputs.join("\n") + "\n")
      expect(status.success?).to be(true), err
      expected = inputs.map do |input|
        result = simulate(input)
        "#{result.stack.join(',')}/#{result.lookahead}"
      end
      expect(expected.uniq.size).to eq(inputs.size)
      actual = out.split("--\n").map { |report| report.split.first }
      expect(actual).to eq(expected)
    end
  end

  it "diagnoses from the last shifted state across reductions and recovery without allocating a journal" do
    Dir.mktmpdir do |dir|
      spec = File.join(dir, "states.errors")
      File.write(spec, <<~SPEC)
        rule diagnose = parse error
        | A @ BAD { puts("after A"); }
        | ';' @ BAD { puts("after recovery"); }
        | / lines: . @ BAD { puts("start"); }
        | { puts("other"); }
      SPEC
      compiler = ENV.fetch("COMPILER", "cc")
      source = File.join(dir, compiler.include?("++") ? "states.cpp" : "states.c")
      binary = File.join(dir, "states")
      Lrama::Command.new(["--error-messages=#{spec}", "-o", source, path]).run
      _, err, status = Open3.capture3(compiler, "-DTEST_STATE_MATCHER", "-DTEST_JOURNAL_OOM=0",
                                      "-DYYINITDEPTH=64", source, "-o", binary)
      expect(status.success?).to be(true), err
      out, err, status = Open3.capture3(binary, "!;a!;!;")
      expect([status.exitstatus, out.lines.map(&:chomp), err]).to eq([0, ["start", "after A", "after recovery"], ""])
    end
  end

  it "returns memory exhaustion when a reduced frame cannot be saved" do
    with_parser("-DTEST_JOURNAL_OOM=0") do |binary|
      out, err, status = Open3.capture3(binary, "a!")
      expect([status.exitstatus, out, err]).to eq([2, "memory exhausted\n", ""])
    end
  end

  it "returns memory exhaustion when a shift cannot snapshot a previously exposed frame" do
    with_parser("-DYYINITDEPTH=64", "-DTEST_JOURNAL_OOM=1", snapshot_aliases: true) do |binary|
      out, err, status = Open3.capture3(binary, "va+!")
      expect([status.exitstatus, out, err]).to eq([2, "memory exhausted\n", ""])
    end
  end

  it "keeps the snapshot bounded when unrelated tokens accumulate above one exposed frame" do
    with_parser("-DYYINITDEPTH=256", "-DTEST_JOURNAL_OOM=4", snapshot_aliases: true) do |binary|
      out, err, status = Open3.capture3(binary, "va" + "+" * 100 + "!;")
      expect(status.success?).to be(true), out + err
    end
  end
end
