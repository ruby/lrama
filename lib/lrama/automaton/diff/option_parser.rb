# rbs_inline: enabled
# frozen_string_literal: true

require "optparse"

module Lrama
  module Automaton
    module Diff
      class OptionParser
        VERDICTS = %w[identical renamed equivalent extension restriction changed].freeze

        attr_reader :impact, :actions, :examples, :check_scope #: bool
        attr_reader :scope, :allow #: Array[String]?
        attr_reader :mode #: Symbol
        attr_reader :explain #: Integer
        attr_reader :old_path, :new_path #: String
        attr_reader :defines, :old_defines, :new_defines #: Hash[String, String?]
        attr_reader :old_lr_type, :new_lr_type #: String?
        attr_reader :stages #: Array[Symbol]
        attr_reader :context #: Integer
        attr_reader :similarity #: Float
        attr_reader :output #: String?
        attr_reader :format #: String
        attr_reader :lookaheads, :exit_code #: bool
        attr_reader :color #: bool?

        # @rbs (Array[String] argv) -> void
        def initialize(argv)
          @defines = {}
          @old_defines = {}
          @new_defines = {}
          @stages = Matcher::STAGES
          @context = 0
          @actions = @examples = true
          @impact = @check_scope = false
          @mode = :named
          @explain = 0
          @similarity = 0.5
          @lookaheads = true
          @exit_code = false
          @format = "text"

          parser = ::OptionParser.new do |o|
            o.banner = "Usage: lrama diff [options] OLD NEW"
            o.separator "Compare two grammars or automaton snapshots."
            o.separator ""
            o.separator "Input:"
            o.on("-D", "--define=NAME[=VALUE]", "set a define on both inputs") { |v| add_define(@defines, v) }
            o.on("--old-define=NAME[=VALUE]", "set a define on OLD") { |v| add_define(@old_defines, v) }
            o.on("--new-define=NAME[=VALUE]", "set a define on NEW") { |v| add_define(@new_defines, v) }
            o.on("--old-lr-type=TYPE", %w[lalr ielr], "force OLD to use lalr or ielr") { |v| @old_lr_type = v }
            o.on("--new-lr-type=TYPE", %w[lalr ielr], "force NEW to use lalr or ielr") { |v| @new_lr_type = v }
            o.separator "Matching:"
            o.on("--match=LIST", "use matching stages from kernel,isocore,path,similar") do |v|
              stages = v.split(",", -1).map(&:to_sym)
              raise ::OptionParser::InvalidArgument, v if stages.empty? || !(stages - Matcher::STAGES).empty?
              @stages = stages
            end
            o.on("--similarity=RATIO", Float, "minimum kernel similarity (default 0.5)") do |v|
              raise ::OptionParser::InvalidArgument, v.to_s unless v.between?(0, 1)
              @similarity = v
            end
            impact_options(o)
            o.separator "Output:"
            o.on("-f", "--format=FORMAT", %w[text json dot html], "report format (text, json, dot or html)") { |v| @format = v }
            o.on("-o", "--output=FILE", "write report to FILE") { |v| @output = v }
            o.on("--[no-]lookaheads", "include reduction lookahead changes") { |v| @lookaheads = v }
            o.on("--context=N", Integer, "show DOT neighbors within N steps (default 0, -1 for all)") do |v|
              raise ::OptionParser::InvalidArgument, v.to_s if v < -1
              @context = v
            end
            o.on("--[no-]color", "color text output (default on a terminal)") { |v| @color = v }
            o.on("--exit-code", "exit with status 1 when changes are found") { @exit_code = true }
            o.on("-h", "--help", "show this help") { puts o; exit 0 }
          end
          paths = parser.parse(argv)
          @impact = true if @format == "html"
          raise ::OptionParser::InvalidArgument, parser.banner unless paths.size == 2
          @old_path, @new_path = paths.fetch(0), paths.fetch(1)
        end

        private

        # @rbs (::OptionParser o) -> void
        def impact_options(o)
          o.separator "Impact analysis:"
          o.on("--impact", "classify changes to the parser tables") { @impact = true }
          o.on("--no-actions", "ignore changes to action bodies") { @actions = false }
          o.on("--scope[=LIST]", "fail on changed rows outside LIST (default: edited nonterminals)") do |v|
            @impact = @check_scope = true
            @scope = list(v) if v
          end
          o.on("--allow=LIST", "allow only these verdicts: #{VERDICTS.join(',')}") do |v|
            values = list(v)
            raise ::OptionParser::InvalidArgument, v unless (values - VERDICTS).empty?
            @allow = values
            @impact = true
          end
          o.on("--explain[=N]", Integer, "explain up to N out-of-scope lookaheads (default 3)") do |v|
            raise ::OptionParser::InvalidArgument, v.to_s if v && v.negative?
            @explain = v || 3
            @impact = true
          end
          o.on("--[no-]examples", "check example token sequences") { |v| @impact = true; @examples = v }
          o.on("--ignore-unit-rules", "ignore one-sided unit reductions") { @impact = true; @mode = :unit }
          o.on("--structural[=empty]", "pair rules by structure and optionally skip empty reductions") do |v|
            raise ::OptionParser::InvalidArgument, v if v && v != "empty"
            @mode = v ? :empty : :structural
            @impact = true
          end
        end

        # @rbs (String value) -> Array[String]
        def list(value)
          entries = value.split(",", -1)
          raise ::OptionParser::InvalidArgument, value if entries.empty? || entries.any?(&:empty?)
          entries.uniq
        end

        # @rbs (Hash[String, String?] defines, String argument) -> void
        def add_define(defines, argument)
          key, value = argument.split("=", 2)
          raise ::OptionParser::InvalidArgument, argument if !key || key.empty?
          defines[key] = value
        end
      end
    end
  end
end
