# frozen_string_literal: true

require "stringio"
require_relative "pipeline"

module Lrama
  class Command
    LRAMA_LIB = File.realpath(File.join(File.dirname(__FILE__)))
    STDLIB_FILE_PATH = Pipeline::STDLIB_FILE_PATH

    def initialize(argv)
      @logger = Lrama::Logger.new
      @options = OptionParser.parse(argv)
      @tracer = Tracer.new(STDERR, **@options.trace_opts)
      @pipeline = Pipeline.new(debug: @options.debug, locations: @options.locations, define: @options.define, tracer: @tracer)
      @warnings = Warnings.new(@logger, @options.warnings, @options.warning_opts)
    rescue => e
      abort format_error_message(e.message)
    end

    def run
      profile_opts = @options.profile_opts
      return execute_command_workflow if profile_opts.empty?

      Lrama::Reporter::Profile::CallStack.report(profile_opts[:call_stack]) do
        Lrama::Reporter::Profile::Memory.report(profile_opts[:memory]) do
          execute_command_workflow
        end
      end
    end

    private

    def execute_command_workflow
      @tracer.enable_duration
      text = read_input
      grammar = build_grammar(text)
      if (mode = @options.only_preprocess)
        logger = @logger if @options.warnings
        GrammarPrinter.new(grammar, mode: mode, source_path: @options.grammar_file, logger: logger).write($stdout)
        return
      end
      validate_code_qualifiers(grammar) if @options.skeleton == "bison/yacc.c"
      states = @pipeline.compute_states(grammar)
      write_graph_snapshot(grammar, states) if @options.graph_snapshot_file
      context = Lrama::Context.new(states)
      render_reports(states) if @options.report_file
      @tracer.trace(grammar)
      render_diagram(grammar)
      warn_unused_defines(grammar) if @options.skeleton == "bison/yacc.c" && !@options.warning_opts[:none]
      @warnings.warn_inline_midrules(grammar)
      states.validate!(@logger)
      render_output(context, grammar)
      @warnings.warn(grammar, states)
    end

    def read_input
      text = @options.y.binmode.read
      @options.y.close unless @options.y == STDIN
      text.force_encoding(Encoding::UTF_8) if text.encoding == Encoding::BINARY
      text.valid_encoding? ? text : text.b
    end

    def build_grammar(text)
      @pipeline.build_grammar(text, @options.grammar_file, no_inline: @options.no_inline)
    rescue => e
      raise e if @options.debug
      abort format_error_message(e.message)
    end

    def validate_code_qualifiers(grammar)
      grammar.nodes.grep(Grammar::Node::CodeDecl).each do |node|
        next if %w[top requires provides].include?(node.id.s_value)

        message = node.id.location.generate_error_message("unknown %code qualifier '#{node.id.s_value}'")
        abort format_error_message(message)
      end
    end

    def format_error_message(message)
      return message unless Exception.to_tty?

      message.gsub(/.+/, "\e[1m\\&\e[m")
    end

    def write_graph_snapshot(grammar, states)
      graph = Automaton::GraphBuilder.build(states, grammar, lr_type: grammar.ielr_defined? ? :ielr : :lalr,
                                            grammar_file: @options.grammar_file, defines: @options.define)
      File.binwrite(@options.graph_snapshot_file, Automaton::Snapshot.dump(graph))
    end

    def render_reports(states)
      reporter = Reporter.new(**@options.report_opts)
      File.open(@options.report_file, "w+") do |f|
        reporter.report(f, states)
      end
    end

    def render_diagram(grammar)
      return unless @options.diagram

      File.open(@options.diagram_file, "w+") do |f|
        Lrama::Diagram.render(out: f, grammar: grammar)
      end
    end

    def warn_unused_defines(grammar)
      grammar.define.each do |name, value|
        case name
        when "lr.type"
          next if %w[lalr ielr].include?(value)
        when "api.pure"
          next if [nil, "true", "full"].include?(value)
        when "parse.error"
          next if value == "verbose"
        when "api.prefix", "api.token.raw", "lr.eliminate-unit-rules", "parse.trace"
          next
        else
          message = "unused %define variable '#{name}'"
        end

        message ||= value ? "unsupported value for %define #{name}: #{value}" : "missing value for %define #{name}"
        node = grammar.nodes.reverse_each.find { |n| n.is_a?(Grammar::Node::DefineDecl) && n.variable == name }
        @logger.warn(node ? node.location.generate_error_message(message).chomp : message)
      end
    end

    def render_output(context, grammar)
      out = StringIO.new
      Lrama::Output.new(
        out: out,
        output_file_path: @options.outfile,
        template_name: @options.skeleton,
        grammar_file_path: @options.grammar_file,
        header_file_path: @options.header_file,
        context: context,
        grammar: grammar,
        error_recovery: @options.error_recovery,
      ).render
      File.binwrite(@options.outfile, out.string)
    rescue ParseError => e
      raise if @options.debug
      abort format_error_message(e.message)
    end
  end
end
