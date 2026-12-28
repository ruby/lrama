# rbs_inline: enabled
# frozen_string_literal: true

require "json"
require "optparse"

module Lrama
  module Impact
    class Command
      # @rbs (Array[String] argv) -> void
      def initialize(argv)
        @argv = argv
        @format = "text"
        @what_if = false
        @addition = nil #: String?
      end

      # @rbs () -> Integer
      def run
        path, names = parse_options
        pipeline = Pipeline.new
        source = File.open(path) { |io| Pipeline.read_input(io) }
        grammar = pipeline.build_grammar(source, path)
        analysis = Analysis.new(grammar, pipeline.compute_states(grammar, ielr: false))
        symbols = names.map { |name| analysis.nonterminal(name) }
        trials = Trials.new(grammar, path) if @what_if || @addition
        reports = symbols.map do |symbol|
          data = analysis.analyze(symbol).merge(grammar: path)
          data[:what_if] = changes(trials, symbol) if trials
          data
        end
        puts @format == "json" ? JSON.pretty_generate(reports) : reports.map { |report| render(report) }.join("\n")
        0
      rescue StandardError => e
        warn "lrama impact: #{e.message}"
        2
      end

      private

      # @rbs (Trials trials, Grammar::Symbol symbol) -> Array[report]
      def changes(trials, symbol)
        changes = @what_if ? trials.deletions(symbol) : [] #: Array[report]
        changes << trials.addition(symbol, @addition) if @addition
        changes
      end

      # @rbs () -> [String, Array[String]]
      def parse_options
        parser = ::OptionParser.new do |o|
          o.banner = "Usage: lrama impact [options] GRAMMAR SYMBOL..."
          o.on("--what-if", "rebuild after deleting each alternative separately") { @what_if = true }
          o.on("--add=RHS", "rebuild after adding one alternative to SYMBOL") { |v| @addition = v }
          o.on("-f", "--format=FORMAT", %w[text json], "report format (text or json)") { |v| @format = v }
          o.on("-h", "--help", "show this help") { puts o; exit 0 }
        end
        args = parser.parse(@argv)
        raise ::OptionParser::InvalidArgument, parser.banner if args.size < 2
        raise ArgumentError, "--add requires exactly one symbol" if @addition && args.size != 2
        [args.fetch(0), args.drop(1)]
      end

      # @rbs (report data) -> String
      def render(data)
        out = +"Nonterminal #{data[:symbol]} (#{data[:grammar]}, #{data[:states]} states)\n"
        out << "Rules (#{data[:rules].size})\n"
        data[:rules].each { |rule| out << "  #{rule}\n" }
        out << "  nullable: #{data[:nullable]}   FIRST: #{data[:first].join(' ')}\n"
        out << "Used directly by #{data[:used_by].size} rules\n"
        data[:used_by].each { |rule| out << "  #{rule}\n" }
        data[:references].each { |ref| out << "  line #{ref[:line]}: #{ref[:reference]} in #{ref[:rule]}\n" }
        out << "States (LALR)\n"
        omitted = data[:omitted_states]
        out << "  omitted from parser: #{omitted.join(', ')}\n" unless omitted.empty?
        data[:regions].each { |region, ids| out << "  #{region}: #{ids.size}\n" }
        bound = data[:lr0_guarantee]
        out << "LR(0) guarantee (#{bound[:assumption]})\n"
        out << "  item sets and transitions cannot change in #{bound[:unchanged_states]} of #{data[:states]} states; they may change in #{bound[:may_change_states]}\n"
        out << "  #{bound[:limitation]}\n"
        out << "Contexts (#{data[:contexts].size})\n"
        data[:contexts].each do |context|
          out << "  state #{context[:state]}  #{context[:kernel].join(' ; ')}\n"
          out << "    followed by: #{context[:follow].join(' ')}\n"
        end
        data[:what_if]&.each { |trial| out << render_trial(trial) }
        out
      end

      # @rbs (report trial) -> String
      def render_trial(trial)
        out = +"What if #{trial[:change]} #{trial[:rule]}\n"
        return out << "  error: #{trial[:error]}\n" if trial[:error]
        out << "  verdict: #{trial[:verdict]}   changed states: #{trial[:changed_states]}   outside scope: #{trial[:outside_scope]}\n"
        out << "  table changed: #{trial[:table_changed]}   annotation only: #{trial[:annotation_only]}\n"
        out << "  conflicts S/R #{trial[:shift_reduce].join(' -> ')}   R/R #{trial[:reduce_reduce].join(' -> ')}\n"
        if (example = trial[:example])
          out << "  example: #{example[:tokens].join(' ')} (#{example[:old]} -> #{example[:new]})\n"
        end
        out
      end
    end
  end
end
