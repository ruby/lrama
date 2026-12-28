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
      end

      # @rbs () -> Integer
      def run
        path, names = parse_options
        pipeline = Pipeline.new
        source = File.open(path) { |io| Pipeline.read_input(io) }
        grammar = pipeline.build_grammar(source, path)
        analysis = Analysis.new(grammar, pipeline.compute_states(grammar, ielr: false))
        reports = names.map { |name| analysis.analyze(analysis.nonterminal(name)).merge(grammar: path) }
        puts @format == "json" ? JSON.pretty_generate(reports) : reports.map { |report| render(report) }.join("\n")
        0
      rescue StandardError => e
        warn "lrama impact: #{e.message}"
        2
      end

      private

      # @rbs () -> [String, Array[String]]
      def parse_options
        parser = ::OptionParser.new do |o|
          o.banner = "Usage: lrama impact [options] GRAMMAR SYMBOL..."
          o.on("-f", "--format=FORMAT", %w[text json], "report format (text or json)") { |v| @format = v }
          o.on("-h", "--help", "show this help") { puts o; exit 0 }
        end
        args = parser.parse(@argv)
        raise ::OptionParser::InvalidArgument, parser.banner if args.size < 2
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
        out << "States\n"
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
        out
      end
    end
  end
end
