# rbs_inline: enabled
# frozen_string_literal: true

require "optparse"

module Lrama
  module Automaton
    module Diff
      class OptionParser
        ALLOWED = {
          "identical" => %w[identical],
          "renamed" => %w[identical renamed],
          "equivalent" => %w[identical renamed equivalent],
          "extension" => %w[identical renamed equivalent extension],
          "restriction" => %w[identical renamed equivalent restriction],
          "changed" => %w[identical renamed equivalent extension restriction changed],
        }.freeze

        attr_reader :explain #: Integer?
        attr_reader :examples #: bool
        attr_reader :allow #: Array[String]?
        attr_reader :impact, :check_scope #: bool
        attr_reader :scope #: Array[String]?
        attr_reader :old_path, :new_path #: String
        attr_reader :defines, :old_defines, :new_defines #: Hash[String, String?]
        attr_reader :old_lr_type, :new_lr_type #: String?
        attr_reader :stages #: Array[Symbol]
        attr_reader :context #: Integer
        attr_reader :similarity #: Float
        attr_reader :output #: String?
        attr_reader :format #: String
        attr_reader :lookaheads, :actions, :exit_code #: bool
        attr_reader :color #: bool?

        # @rbs (Array[String] argv) -> void
        def initialize(argv)
          @defines = {}
          @old_defines = {}
          @new_defines = {}
          @stages = Matcher::STAGES
          @context = 0
          @similarity = 0.5
          @examples = true
          @lookaheads = true
          @actions = true
          @exit_code = false
          @impact = @check_scope = false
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
            o.separator "Impact analysis:"
            o.on("--impact", "summarize table changes outside edited nonterminals") { @impact = true }
            o.on("--no-examples", "skip the search for example inputs") { @impact = true; @examples = false }
            o.on("--explain=N", Integer, "limit explanations for out-of-scope lookahead changes") do |value|
              raise ::OptionParser::InvalidArgument, value.to_s if value.negative?
              @impact = true
              @explain = value
            end
            o.on("--allow=VERDICT", "require this verdict or stronger: #{ALLOWED.keys.join(', ')}") do |value|
              @impact = true
              @allow = ALLOWED.fetch(value) { raise ::OptionParser::InvalidArgument, value }
            end
            o.on("--scope[=LIST]", "fail on changes outside the edited or listed nonterminals") do |v|
              @impact = @check_scope = true
              @scope = parse_scope(v) if v
            end
            o.separator "Output:"
            o.on("-f", "--format=FORMAT", %w[text json dot html], "report format (text, json, dot or html)") { |v| @format = v }
            o.on("-o", "--output=FILE", "write report to FILE") { |v| @output = v }
            o.on("--no-actions", "ignore changes to rule action bodies") { @actions = false }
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

        # @rbs (String value) -> Array[String]
        def parse_scope(value)
          names = value.split(",", -1)
          raise ::OptionParser::InvalidArgument, value if names.empty? || names.any?(&:empty?)
          names.uniq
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
