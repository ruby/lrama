# frozen_string_literal: true

# Run from the checkout with an opam switch containing lrgrep.0.9 and menhir:
#   opam source lrgrep.0.9 --dir=/tmp/lrgrep-0.9
#   opam exec -- ruby doc/development/syntax_diagnostic_reference.rb /tmp/lrgrep-0.9
require "tmpdir"
require "open3"
require "json"
require_relative "../../lib/lrama"
require_relative "../../lib/lrama/error_reporting/coverage"
require_relative "../../lib/lrama/error_reporting/machine"
require_relative "../../lib/lrama/error_reporting/syntax/parser"

def run(*args, input: "")
  stdout, stderr, status = Open3.capture3(*args, stdin_data: input)
  raise "#{args.join(' ')} failed (#{status.exitstatus})\n#{stderr}" unless status.success?
  stdout
end

def driver(entry, tokens)
  <<~OCAML
    module I = Parser.MenhirInterpreter

    let token = function
      #{tokens.map { |t| "| \"#{t}\" -> Parser.#{t}" }.join("\n  ")}
      | s -> failwith s

    let pos = Lexing.dummy_pos

    let rec eval words report checkpoint =
      match checkpoint with
      | I.InputNeeded state ->
          (match words with
           | [] -> failwith "incomplete test input"
           | word :: rest ->
               let next = (token word, pos, pos) in
               let on_error () =
                 Option.value ~default:0 (Diagnosis.error_message state next) in
               eval rest on_error (I.offer checkpoint next))
      | I.Shifting _ | I.AboutToReduce _ -> eval words report (I.resume checkpoint)
      | I.HandlingError _ | I.Rejected -> report ()
      | I.Accepted _ -> -1

    let () =
      try while true do
        let words = String.split_on_char ' ' (read_line ()) in
        print_int (eval words (fun () -> failwith "no lookahead") (Parser.Incremental.#{entry} pos));
        print_newline ()
      done with End_of_file -> ()
  OCAML
end

def native_sentences(report)
  report.fetch("reports").flat_map do |rule|
    rule.fetch("cases").flat_map do |group|
      group.fetch("sentences").flat_map do |sample|
        sample.fetch("failing").map { |t| sample.fetch("sentence").split + [t] }
      end
    end
  end
end

def check_suggestions(view, coverage, gaps)
  proposals = coverage.fetch("patterns")
  return if proposals.empty? && gaps.empty?
  # Compare the two enumerations in the reference vocabulary. One item filter
  # can describe several last-shift states with the same rejected lookahead.
  suggestions = proposals.values.join(" {}\n") + " {}"
  source = Lrama::ErrorReporting::Syntax::Parser.parse("rule proposals = parse error\n" + suggestions, "suggestions")
  machine = Lrama::ErrorReporting::Machine.new(view, source, "suggestions")
  expected = coverage.fetch("reports").flat_map do |report|
    report.fetch("cases").flat_map do |c|
      c.fetch("sentences").flat_map { |s| s.fetch("failing").map { |t| [c.fetch("pattern"), t] } }
    end
  end
  actual = gaps.flat_map do |gap|
    matches = machine.patterns.first.each_index.select do |i|
      machine.match_clause(machine.patterns.first.fetch(i), gap.stack, view.terminal_number(gap.lookahead))
    end
    raise "no reference suggestion for #{gap.sentence.join(' ')}" if matches.empty?
    matches.map { |i| [proposals.keys.fetch(i), gap.lookahead] }
  end
  raise "suggestion/lookahead mismatch: #{expected.uniq} vs #{actual.uniq}" unless actual.uniq.sort == expected.uniq.sort
end

def build_reference(source, name, omit_last)
  unit_grammar = run("menhir", "--only-preprocess-uu", File.join(source, "examples", name, "parser.mly"))
  tokens = unit_grammar.scan(/^%token (\w+)$/).flatten
  entry = unit_grammar.match(/^%start (\w+)$/)[1]
  # Replace action bodies in the release examples with clause numbers at test time.
  actions = File.read(File.join(source, "examples", name, "parse_errors.lrgrep")).sub(/\A.*?(?=^rule )/m, "")
  clause = 0
  spec = actions.gsub(/\{[^{}]*\}/m) { "{ #{clause += 1} }" }
  spec = spec[0...spec.rindex(/^\|/)] if omit_last

  File.write("parser.mly", unit_grammar)
  File.write("patterns", spec)
  File.write("dune-project", "(lang dune 3.0)\n(using menhir 2.1)\n")
  File.write("driver.ml", driver(entry, tokens))
  File.write("dune", <<~DUNE)
    (menhir (modules parser) (flags --table --inspection --cmly))
    (rule (target diagnosis.ml) (deps parser.cmly patterns)
      (action (run lrgrep -g parser.cmly -s patterns compile -o %{target})))
    (executable (name driver) (libraries lrgrep.runtime menhirLib))
  DUNE
  run("dune", "build", "--profile", "release", "driver.exe")
  [unit_grammar, spec, tokens, entry]
end

def compare(source, name, end_token, omit_last:)
  unit_grammar, spec, tokens, entry = build_reference(source, name, omit_last)
  cmly = "_build/default/parser.cmly"
  native = ["lrgrep", "-g", cmly, "--terminal-display", "name", "--report-format", "json"]
  reference = native_sentences(JSON.parse(run(*native, "enumerate", "-a")))
  run(*native, "-s", "patterns", "compile", "--cover-report", "coverage.json", "-o", "unused.ml")
  coverage = JSON.parse(File.read("coverage.json"))
  missing = native_sentences(coverage)

  pipeline = Lrama::Pipeline.new
  yacc = unit_grammar.gsub(/^%type .*\n/, "").gsub(/\{\}|\[@name [^\]]+\]/, "")
  grammar = pipeline.build_grammar(yacc, "parser.y")
  states = pipeline.compute_states(grammar)
  context = Lrama::Context.new(states)
  view = Lrama::ErrorReporting::GrammarView.new(grammar, states, context)
  # Lrama's augmented start item has a trailing YYEOF; Menhir's ends at the start symbol.
  yacc_spec = spec.gsub(%r{/ \. #{Regexp.escape(entry)}$}, "/ . #{entry} YYEOF")
  parsed = Lrama::ErrorReporting::Syntax::Parser.parse(yacc_spec, "patterns")
  machine = Lrama::ErrorReporting::Machine.new(view, parsed, "patterns")
  simulator = Lrama::ErrorReporting::Simulator.new(context)
  report = Lrama::ErrorReporting::Coverage.new(view).analyze(parsed, machine)
  raise "incomplete enumeration" unless report.complete

  # Menhir accepts as soon as the explicit sentence terminator shifts. Limit both
  # parsers to one sentence and exclude scanner-internal tokens from test input.
  portable = lambda { |w| (w - tokens).empty? && !w[0...-1].include?(end_token) }
  raise "reference emitted an unexpected token sequence" unless (reference + missing).all?(&portable)
  portable_gaps = report.uncovered.select { |g| portable.call(g.sentence) }
  check_suggestions(view, coverage, portable_gaps)
  gaps = portable_gaps.map(&:sentence)
  inputs = (0..3).flat_map { |n| (tokens - [end_token]).repeated_permutation(n).to_a }
  inputs = (inputs + reference + missing + gaps).map do |w|
    w.last == end_token ? w : w + [end_token]
  end.uniq
  native_ids = run("_build/default/driver.exe", input: inputs.map { |w| w.join(" ") }.join("\n") + "\n").lines.map { |s| Integer(s) }
  raise "native driver dropped input" unless native_ids.size == inputs.size
  results = {}
  inputs.zip(native_ids).each do |words, expected|
    result = simulator.parse(words.map { |t| view.terminal_number(t) })
    selected = -1
    unless result.accepted?
      c = machine.patterns.first.index { |group| machine.match_clause(group, result.stack, result.lookahead) }
      selected = c ? c + 1 : 0
    end
    raise "#{name}: #{words.join(' ')}: native clause #{expected}, Lrama clause #{selected}" unless selected == expected
    results[words] = selected
  end
  (gaps + missing).each do |w|
    words = w.last == end_token ? w : w + [end_token]
    raise "#{name}: covered enumeration witness #{w.inspect}" unless results.fetch(words).zero?
  end
  if omit_last && (gaps.empty? || missing.empty?)
    raise "#{name}: removing a clause should reveal a gap in both reports"
  end
  puts "#{name} (#{omit_last ? "last clause omitted" : "all clauses"}): #{inputs.size} inputs, #{reference.size} native enumeration witnesses, #{gaps.size} Lrama and #{missing.size} native coverage witnesses"
end

source = File.expand_path(ARGV.fetch(0))
{"calc" => "EOL", "tiny" => "EOF"}.each do |name, terminator|
  [false, true].each do |omit_last|
    Dir.mktmpdir("syntax-diagnostic-reference-") { |dir| Dir.chdir(dir) { compare(source, name, terminator, omit_last: omit_last) } }
  end
end
