# rbs_inline: enabled
# frozen_string_literal: true

require "optparse"
require "strscan"

require_relative "simulator"

module Lrama
  module ErrorReporting
    class Command
      # @rbs (String command, Array[String] argv) -> void
      def initialize(command, argv)
        @command = command
        @argv = argv
        @defines = {} #: Hash[String, String?]
        @path = nil #: String?
        @locations = false
        @format = nil #: String?
        @sentences = false
        @strict = false
        @timeout = nil #: Float?
      end

      # @rbs () -> void
      def run
        grammar_file = parse_options
        pipeline = Lrama::Pipeline.new(define: @defines, locations: @locations)
        grammar = pipeline.build_grammar(File.read(grammar_file), grammar_file)
        states = pipeline.compute_states(grammar)
        states.validate!(Lrama::Logger.new(STDERR))
        context = Lrama::Context.new(states, preserve_unit_rules: true)
        view = GrammarView.new(grammar, states, context)
        if @command == "interpret-error"
          program = ErrorReporting.compile(@path, grammar, view) if @path
          interpret(context, view, program)
        else
          _, report = ErrorReporting.analyze(@path, grammar, view, timeout: @timeout || DEFAULT_TIMEOUT)
          report_coverage(report, grammar_file)
        end
      rescue StandardError => e
        warn "lrama #{@command}: #{e.message}"
        exit 2
      end

      private

      # @rbs () -> String
      def parse_options
        parser = ::OptionParser.new do |o|
          spec = @command == "check-errors" ? " -s FILE" : ""
          o.banner = "Usage: lrama #{@command}#{spec} [options] GRAMMAR"
          o.on("-s FILE", "--error-messages=FILE", "read error patterns from FILE") { |v| @path = v }
          o.on("-DNAME[=VALUE]", "--define=NAME[=VALUE]", "define a grammar variable") do |v|
            key, value = v.split("=", 2)
            @defines[key] = value
          end
          o.on("--locations", "enable location support") { @locations = true }
          if @command == "list-errors"
            o.on("--sentences", "include a witness token sequence for each gap") { @sentences = true }
            o.on("--format=FORMAT", %w[markdown json], "enumeration format (markdown or json)") { |v| @format = v }
          end
          if @command != "interpret-error"
            o.on("--strict", "fail if coverage is incomplete or a clause is redundant") { @strict = true }
            o.on("--timeout=SECONDS", Float, "time limit for coverage analysis (default #{DEFAULT_TIMEOUT}s)") do |v|
              raise Error, "--timeout must be finite and nonnegative" unless v.finite? && v >= 0
              @timeout = v
            end
          end
          o.on("-h", "--help", "show this help") { puts o; exit }
        end
        parser.permute!(@argv)
        raise Error, parser.banner unless @argv.size == 1
        raise Error, "missing -s FILE" if @command == "check-errors" && !@path

        @argv.fetch(0)
      end

      # @rbs (Coverage::Report report, String grammar_file) -> void
      def report_coverage(report, grammar_file)
        formatter = ReportFormatter.new(report)
        if @command == "list-errors"
          print(@format == "json" ? formatter.json(sentences: @sentences) : formatter.markdown(sentences: @sentences))
          return unless @strict
        end
        messages = formatter.diagnostics
        messages.each { |message| warn "#{@path || grammar_file}: #{message}" }
        exit 1 if @strict && !messages.empty?
      end

      # @rbs (Context context, GrammarView view, Codegen::C? program) -> void
      def interpret(context, view, program)
        simulator = Simulator.new(context)
        $stdin.each_line do |line|
          result = simulator.parse(token_numbers(line, view))
          if result.accepted?
            puts "accepted"
            next
          end

          puts "token #{result.position + 1}: unexpected #{view.symbol_name(result.lookahead)}"
          puts "stack: #{result.stack.join(' ')}"
          puts program.matches(result.stack, result.lookahead) if program
        end
      end

      # @rbs (String line, GrammarView view) -> Array[Integer]
      def token_numbers(line, view)
        scanner = StringScanner.new(line)
        tokens = [] #: Array[Integer]
        until scanner.eos?
          next if scanner.skip(/\s+/)

          name = scanner.scan(/"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[^\s'"]+/)
          raise Error, "invalid token spelling near #{scanner.rest.inspect}" unless name
          tokens << view.terminal_number(name)
        end
        tokens
      end
    end
  end
end
