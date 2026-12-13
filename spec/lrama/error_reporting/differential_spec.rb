# frozen_string_literal: true

require "open3"
require "lrama/error_reporting/simulator"
require "lrama/error_reporting/syntax/parser"

RSpec.describe "Syntax diagnostics for printf conversion directives" do
  let(:path) { fixture_path("error_reporting/format.y") }
  let(:spec_path) { fixture_path("error_reporting/format.errors") }
  let(:pipeline) { Lrama::Pipeline.new }
  let(:grammar) { pipeline.build_grammar(File.read(path), path) }
  let(:states) { pipeline.compute_states(grammar) }
  let(:context) { Lrama::Context.new(states) }
  let(:view) { Lrama::ErrorReporting::GrammarView.new(grammar, states, context) }
  let(:simulator) { view.simulator }
  let(:machine) do
    spec = Lrama::ErrorReporting::Syntax::Parser.parse(File.read(spec_path), spec_path)
    Lrama::ErrorReporting::Machine.new(view, spec, spec_path)
  end
  let(:token_numbers) do
    tokens = { "!" => view.terminal_number("BAD") }
    ('0'..'9').each { |c| tokens[c] = view.terminal_number("DIGIT") }
    %w[% - * d x].each { |c| tokens[c] = view.terminal_number("'#{c}'") }
    tokens
  end

  def mutated_directives(count)
    random = Random.new(733)
    inputs = {}
    while inputs.size < count
      flag = random.rand(2).zero? ? "-" : ""
      digits = Array.new(random.rand(1..14)) { random.rand(10) }.join
      conversion = random.rand(2).zero? ? "d" : "x"
      candidates = ["%#{flag}#{digits}!", "%#{flag}#{digits}", "%#{flag}#{digits}*",
                    "%#{flag}#{digits}#{conversion}!", "#{digits}#{conversion}"]
      inputs[candidates.sample(random: random)] = true
    end
    inputs.keys
  end

  def ruby_diagnostic(input)
    result = simulator.parse(input.each_char.map { |char| token_numbers.fetch(char) })
    return "accepted" if result.accepted?

    machine.patterns.first.each_with_index do |patterns, index|
      pattern = patterns.first
      frames = machine.match(pattern, result.stack, result.lookahead)
      next unless frames
      # Before a conversion letter, each byte of the directive occupies one frame.
      case index
      when 0
        column = frames.fetch(pattern.captures.fetch("digit")).last
        digit = input[column - 1].to_i
        next if digit < 5
        return "digit #{digit} at #{column}"
      when 1
        first, last = frames.fetch(pattern.captures.fetch("size"))
        return "width #{first}..#{last + 1}"
      when 2 then return "incomplete"
      when 3 then return "start"
      when 4 then return "invalid"
      end
    end
    raise "no matching clause for #{input.inspect}"
  end

  it "agrees on clauses, values and spans for 10,000 distinct mutations" do
    known = {"%d" => "accepted", "%-12x" => "accepted", "%*d" => "accepted", "%%" => "accepted",
             "%-57!" => "digit 7 at 4", "%-42!" => "width 3..5", "%!" => "width 2..2",
             "%3" => "incomplete", "4d" => "start", "%d!" => "invalid", "%3*" => "invalid"}
    inputs = known.keys + mutated_directives(10_000)
    Dir.mktmpdir do |dir|
      compiler = ENV.fetch("COMPILER", "cc")
      source = File.join(dir, compiler.include?("++") ? "format.cpp" : "format.c")
      binary = File.join(dir, "format")
      Lrama::Command.new(["--error-messages=#{spec_path}", "-o", source, path]).run
      _, error, status = Open3.capture3(compiler, source, "-o", binary)
      expect(status.success?).to be(true), error
      out, error, status = Open3.capture3(binary, stdin_data: inputs.join("\n") + "\n")
      expect(status.success?).to be(true), error
      lines = out.lines.map(&:chomp)
      expect(lines.take(known.size)).to eq(known.values)
      expect(lines.size).to eq(inputs.size)
      inputs.each_with_index do |input, i|
        expect(lines[i]).to eq(ruby_diagnostic(input)), "diagnostic mismatch for #{input.inspect}"
      end
    end
  end

  it "keeps an earlier successful capture while a greedy continuation can still match" do
    Dir.mktmpdir do |dir|
      spec = File.join(dir, "greedy.errors")
      File.write(spec, <<~'SPEC')
        rule diagnose = parse error
        | (d=DIGIT; DIGIT | d=DIGIT | d='d'; 'd'**) @ '*' { printf("ordinary %d\n", $d); }
        | (DIGIT | '%'; d=DIGIT)**; d=DIGIT @ '%' { printf("repeated %d\n", $d); }
        | d=_; ('-' | DIGIT); _** @ '-' { printf("choice %d\n", @d.first_column); }
        | d=DIGIT; _** @ BAD { printf("digit %d at %d\n", $d, @d.first_column); }
        | span=[[digits]] @ YYEOF { printf("span %d..%d\n", @span.first_column, @span.last_column); }
        | { puts("invalid"); }
      SPEC
      compiler = ENV.fetch("COMPILER", "cc")
      source = File.join(dir, compiler.include?("++") ? "greedy.cpp" : "greedy.c")
      binary = File.join(dir, "greedy")
      Lrama::Command.new(["--error-messages=#{spec}", "-o", source, path]).run
      _, err, status = Open3.capture3(compiler, source, "-o", binary)
      expect(status).to be_success, err
      out, _, status = Open3.capture3(binary, stdin_data: "%349!\n%349\n%349*\n%349%\n%9%\n%-349-\n")
      expect(status).to be_success
      expect(out).to eq("digit 3 at 2\nspan 2..5\nordinary 9\nrepeated 3\nrepeated 9\nchoice 2\n")
    end
  end
end
