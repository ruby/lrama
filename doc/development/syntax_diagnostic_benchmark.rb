# frozen_string_literal: true

require "benchmark"
require "tmpdir"
require_relative "../../lib/lrama"

abort "Usage: ruby #{$PROGRAM_NAME} path/to/parse.tmp.y [clause-count]" unless (1..2).cover?(ARGV.size)
path = ARGV.fetch(0)
count = Integer(ARGV.fetch(1, "100"))
abort "clause-count must be positive" unless count.positive?

pipeline = Lrama::Pipeline.new
grammar = pipeline.build_grammar(File.read(path), path)
grammar.define["parse.error"] = "custom"
states = pipeline.compute_states(grammar)
context = Lrama::Context.new(states)
source = StringIO.new
output = Lrama::Output.new(out: source, output_file_path: "parse.c", template_name: "bison/yacc.c",
                           grammar_file_path: path, grammar: grammar, context: context)
output.render

# Count integer array payloads, excluding C source formatting and alignment.
def table_bytes(source)
  widths = {"int" => [0].pack("i").bytesize, "yytype_int8" => 1, "yytype_uint8" => 1,
            "yytype_int16" => 2, "yytype_uint16" => 2}
  source.scan(/static const (\w+) (yy\w+)\[\]\s*=\s*\{\s*([-\d,\s]+)\s*\};/).sum do |type, _, values|
    values.scan(/-?\d+/).size * widths.fetch(type)
  end
end

# The benchmark filter has X at the end of the item, so sample only symbols
# that can actually appear there in this automaton.
end_symbols = states.states.flat_map { |state| state.items.select(&:end_of_rule?).map { |item| item.rhs.last } }.uniq
names = grammar.nterms.select { |sym| end_symbols.include?(sym) }.map(&:name)
names = names.select { |name| /\A[A-Za-z][A-Za-z_0-9]*\z/.match?(name) }.take(count)
abort "only #{names.size} eligible nonterminals for #{count} clauses" if names.size != count
Dir.mktmpdir do |dir|
  spec = File.join(dir, "benchmark.errors")
  File.write(spec, "rule diagnostic = parse error\n" +
                   names.map { |name| "| [_* / _* . #{name}] { (void) yyctx; }\n" }.join)
  matcher = nil
  elapsed = Benchmark.realtime do
    view = Lrama::ErrorReporting::GrammarView.new(grammar, states, context)
    matcher = Lrama::ErrorReporting.compile(spec, grammar, view).render(output)
  end
  puts "Ruby #{RUBY_VERSION}, #{states.states.size} states, #{names.size} clauses"
  printf "Matcher generation: %.3f s\n", elapsed
  puts "Integer tables: #{table_bytes(matcher)} matcher bytes, #{table_bytes(source.string)} parser bytes"
end
