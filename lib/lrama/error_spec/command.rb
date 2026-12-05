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
        @parser = ::OptionParser.new do |o|
          o.banner = "Usage: lrama error-spec {check|interpret} [-s FILE] [-DNAME=VALUE] [--locations] GRAMMAR"
          o.on("-s FILE", "--error-spec=FILE", "read error patterns from FILE") { |v| @path = v }
          o.on("-DNAME[=VALUE]", "--define=NAME[=VALUE]", "define a grammar variable") do |v|
            key, value = v.split("=", 2)
            @defines[key] = value
          end
          o.on("--locations", "enable location support") { @locations = true }
          o.on("-h", "--help") { puts o; exit }
        end
      end

      # @rbs () -> void
      def run
        @parser.permute!(@argv)
        command, grammar_file = @argv
        raise Error, @parser.banner unless @argv.size == 2 && %w[check interpret].include?(command)
        raise Error, "check requires -s FILE" if command == "check" && !@path

        pipeline = Lrama::Pipeline.new(define: @defines, locations: @locations)
        grammar = pipeline.build_grammar(File.read(grammar_file), grammar_file)
        states = pipeline.compute_states(grammar)
        states.validate!(Lrama::Logger.new(STDERR))
        context = Lrama::Context.new(states)
        view = GrammarView.new(grammar, states, context)
        program = ErrorSpec.compile(@path, grammar, view) if @path
        return if command == "check"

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
