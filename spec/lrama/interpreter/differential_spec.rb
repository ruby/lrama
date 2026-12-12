# frozen_string_literal: true

require "open3"
require "rbconfig"
require "tmpdir"

RSpec.describe "Interpreter and generated C" do
  {
    "integration/after_shift.y" => %w[NUM '+' NUM],
    "integration/calculator.y" => %w['(' NUM '-' NUM ')' '*' NUM],
    "integration/contains_at_reference.y" => [],
    "integration/destructors.y" => %w[NUM '+' NUM],
    "integration/error_recovery.y" => %w[NUM '/' NUM],
    "integration/ielr.y" => %w[a a a a c a],
    "integration/inline_actions.y" => %w['m' NUM NUM NUM NUM],
    "integration/line_number.y" => %w[NUM],
    "integration/named_references.y" => %w[NUM NUM '+' NUM '+'],
    "integration/no_union.y" => %w[NUMBER '+' NUMBER '-' NUMBER],
    "integration/parameterized.y" => %w[ODD '\n' EVEN ';'],
    "integration/params.y" => %w[NUM '-' NUM '*' NUM],
    "integration/printers.y" => %w[NUM '+' NUM '-' NUM],
    "integration/prologue_epilogue_optional.y" => [],
    "integration/structured_tags.y" => %w[NUMBER POINTER],
    "integration/token_numbers.y" => %w[A B C],
    "integration/typed_midrule_actions.y" => %w[NUM NUM '+' NUM '+'],
    "integration/unlikely.y" => %w[NUM '*' NUM '+' NUM],
    "integration/user_defined_parameterized.y" => %w[ODD EVEN ';' ODD EVEN],
    "interpreter/nonassoc.y" => %w[NUM '<' NUM]
  }.each do |fixture, seed|
    %w[lalr ielr].each do |lr_type|
      it "matches #{fixture} in #{lr_type.upcase} mode" do
        compiler = ENV["COMPILER"] || "gcc"
        skip "C compiler unavailable" unless system(compiler, "--version", out: File::NULL, err: File::NULL)

        Dir.mktmpdir do |dir|
          path = File.join(dir, "replay.y")
          bare = run!(RbConfig.ruby, exe_path("lrama"), "--only-preprocess=bare", fixture_path(fixture))
          File.write(path, <<~GRAMMAR + bare)
            %code provides {
              int yylex(YYSTYPE *, YYLTYPE *);
              void yyerror(YYLTYPE *, const char *);
            }
          GRAMMAR

          c_path = File.join(dir, "replay_parser.c")
          executable = File.join(dir, "replay")
          run!(RbConfig.ruby, exe_path("lrama"), "--locations", "-Dlr.type=#{lr_type}",
               "-H#{File.join(dir, "replay_parser.h")}", "-o#{c_path}", path)
          run!(compiler, "-DYYDEBUG=1", "-I", dir, "-o", executable, c_path, fixture_path("interpreter/replay_lexer.c"))

          pipeline = Lrama::Pipeline.new(define: { "lr.type" => lr_type })
          grammar = pipeline.build_grammar(bare, path)
          states = pipeline.compute_states(grammar)
          interpreter = Lrama::Interpreter.new(grammar, states, Lrama::Context.new(states))
          sentence = Lrama::Interpreter::Sentence.new(grammar)
          corpus(seed, grammar).each do |tokens|
            external = sentence.token_numbers(tokens).map { |number| grammar.find_symbol_by_number!(number).token_id }
            _, trace, status = Open3.capture3(executable, stdin_data: external.join(" "))
            reductions = trace.scan(/Reducing stack by rule (\d+)/).flatten.map(&:to_i)
            c_position = trace[/^Reject at token (\d+)$/, 1]&.to_i
            ruby_reductions = []
            result = interpreter.parse(tokens) do |event|
              ruby_reductions << event.rule.id if event.is_a?(Lrama::Interpreter::Event::Reduce)
            end

            aggregate_failures(tokens.inspect) do
              expect(trace).to include("Starting parse")
              expect(status.exitstatus).to eq(result.outcome == :accept ? 0 : 1)
              expect(c_position).to eq(result.position)
              expect(reductions).to eq(ruby_reductions)
              expect(reductions).not_to be_empty if status.success?
            end
          end
        end
      end
    end
  end

  def run!(*args)
    stdout, stderr, status = Open3.capture3(*args)
    raise "#{args.inspect}\n#{stderr}" unless status.success?
    stdout
  end

  def corpus(seed, grammar)
    tokens = grammar.terms.reject { |term| term.eof_symbol? || term.error_symbol? }.map(&:name)
    short = seed.each_index.map { |index| seed.take(index) }
    extras = tokens.map { |token| seed + [token] }
    substitutions = tokens.first(4).flat_map do |token|
      seed.each_index.map { |index| seed.dup.tap { |variant| variant[index] = token } }
    end
    ([[], seed, seed + seed, seed + ["YYEOF"]] + short + extras + substitutions).uniq
  end
end
