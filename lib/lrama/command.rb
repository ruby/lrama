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
      @reporter = Reporter.new(**@options.report_opts)
      @warnings = Warnings.new(@logger, @options.warnings)
    rescue => e
      abort format_error_message(e.message)
    end

    def run
      Lrama::Reporter::Profile::CallStack.report(@options.profile_opts[:call_stack]) do
        Lrama::Reporter::Profile::Memory.report(@options.profile_opts[:memory]) do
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
      states = @pipeline.compute_states(grammar)
      write_graph_snapshot(grammar, states) if @options.graph_snapshot_file
      context = Lrama::Context.new(states, preserve_unit_rules: !@options.error_messages.nil?)
      render_reports(states) if @options.report_file
      @tracer.trace(grammar)
      render_diagram(grammar)
      @warnings.warn_inline_midrules(grammar)
      states.validate!(@logger)
      render_output(context, grammar)
      @warnings.warn(grammar, states)
    end

    def read_input
      text = @options.y.read
      @options.y.close unless @options.y == STDIN
      text
    end

    def build_grammar(text)
      @pipeline.build_grammar(text, @options.grammar_file, no_inline: @options.no_inline)
    rescue => e
      raise e if @options.debug
      abort format_error_message(e.message)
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
      File.open(@options.report_file, "w+") do |f|
        @reporter.report(f, states)
      end
    end

    def render_diagram(grammar)
      return unless @options.diagram

      File.open(@options.diagram_file, "w+") do |f|
        Lrama::Diagram.render(out: f, grammar: grammar)
      end
    end

    def render_output(context, grammar)
      out = StringIO.new
      if @options.error_messages
        view = ErrorReporting::GrammarView.new(grammar, context.states, context)
        error_reporting = ErrorReporting.compile(@options.error_messages, grammar, view)
      end
      Lrama::Output.new(
        out: out,
        output_file_path: @options.outfile,
        template_name: @options.skeleton,
        grammar_file_path: @options.grammar_file,
        header_file_path: @options.header_file,
        context: context,
        grammar: grammar,
        error_recovery: @options.error_recovery,
        error_reporting: error_reporting,
      ).render
      File.write(@options.outfile, out.string)
    rescue ErrorReporting::Error => e
      abort format_error_message(e.message)
    end
  end
end
