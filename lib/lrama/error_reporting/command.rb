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
        program = ErrorReporting.compile(@path, grammar, view) if @path
        interpret(context, view, program) if @command == "interpret-error"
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
          o.on("-h", "--help", "show this help") { puts o; exit }
        end
        parser.permute!(@argv)
        raise Error, parser.banner unless @argv.size == 1
        raise Error, "missing -s FILE" if @command == "check-errors" && !@path

        @argv.fetch(0)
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
