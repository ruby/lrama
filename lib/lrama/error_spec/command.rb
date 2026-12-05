# rbs_inline: enabled
# frozen_string_literal: true

require "optparse"
require "strscan"
require_relative "simulator"

module Lrama
  module ErrorSpec
    class Command
      # @rbs (Array[String] argv) -> void
      def initialize(argv)
        @argv = argv
        @defines = {} #: Hash[String, String?]
        @path = nil #: String?
        @locations = false
        @format = nil #: String?
        @sentences = false
        @strict = false
        @timeout = nil #: Float?
        @parser = ::OptionParser.new do |o|
          o.banner = "Usage: lrama error-spec {check|interpret|enumerate} [options] GRAMMAR"
          o.on("-s FILE", "--error-spec=FILE", "read error patterns from FILE") { |v| @path = v }
          o.on("-DNAME[=VALUE]", "--define=NAME[=VALUE]", "define a grammar variable") do |v|
            key, value = v.split("=", 2)
            @defines[key] = value
          end
          o.on("--locations", "enable location support") { @locations = true }
          o.on("--sentences", "include a witness token sequence for each gap") { @sentences = true }
          o.on("--format=FORMAT", %w[markdown json], "enumeration format (markdown or json)") { |v| @format = v }
          o.on("--strict", "fail if coverage is incomplete or a clause is redundant") { @strict = true }
          o.on("--timeout=SECONDS", Float, "time limit for coverage analysis (default #{DEFAULT_TIMEOUT}s)") { |v| @timeout = v }
          o.on("-h", "--help") { puts o; exit }
        end
      end

      # @rbs () -> void
      def run
        @parser.permute!(@argv)
        command, grammar_file = @argv
        raise Error, @parser.banner unless @argv.size == 2 && %w[check interpret enumerate].include?(command)
        raise Error, "check requires -s FILE" if command == "check" && !@path
        raise Error, "--timeout requires check or enumerate" if @timeout && command == "interpret"
        raise Error, "--timeout must be finite and nonnegative" if @timeout && !(@timeout.finite? && @timeout >= 0)
        raise Error, "--strict requires check or enumerate" if @strict && command == "interpret"
        raise Error, "--sentences requires enumerate" if @sentences && command != "enumerate"
        raise Error, "--format requires enumerate" if @format && command != "enumerate"

        pipeline = Lrama::Pipeline.new(define: @defines, locations: @locations)
        grammar = pipeline.build_grammar(File.read(grammar_file), grammar_file)
        states = pipeline.compute_states(grammar)
        states.validate!(Lrama::Logger.new(STDERR))
        context = Lrama::Context.new(states)
        view = GrammarView.new(grammar, states, context)
        if command != "interpret"
          _, report = ErrorSpec.analyze(@path, grammar, view, timeout: @timeout || DEFAULT_TIMEOUT)
          formatter = ReportFormatter.new(report)
          if command == "enumerate"
            print(@format == "json" ? formatter.json(sentences: @sentences) : formatter.markdown(sentences: @sentences))
          end
          messages = formatter.diagnostics
          messages.each { |message| warn "#{@path || grammar_file}: #{message}" } if command == "check" || @strict
          exit 1 if @strict && !messages.empty?
          return
        end

        program = ErrorSpec.compile(@path, grammar, view) if @path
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
      rescue StandardError => e
        warn "lrama error-spec: #{e.message}"
        exit 2
      end

      private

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
