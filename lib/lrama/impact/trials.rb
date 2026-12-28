# rbs_inline: enabled
# frozen_string_literal: true

require "stringio"

module Lrama
  module Impact
    class Trials
      # @rbs (Grammar grammar, String path) -> void
      def initialize(grammar, path)
        @path = path
        @pipeline = Pipeline.new
        @keys = Automaton::Normalizer.new(grammar)
        @grammar = grammar.dup
        @grammar.nodes = grammar.nodes.reject { |node| node.is_a?(Grammar::Node::EpilogueDecl) }
        # Use the same expansion on both sides because printing can reorder midrule actions.
        @source = expanded(grammar.rules)
        @old_states, @old_graph = build(@pipeline.build_grammar(@source, @path))
      end

      # @rbs (Grammar::Symbol symbol) -> Array[report]
      def deletions(symbol)
        rules = @grammar.find_rules_by_symbol!(symbol)
        rules.map do |rule|
          trial = { change: "-", rule: @keys.rule_key(rule) } #: report
          if rules.size == 1
            trial.merge(error: "cannot delete the only rule for #{symbol.name}")
          else
            source = expanded(@grammar.rules.reject { |r| r.equal?(rule) })
            trial.merge(compare(@pipeline.build_grammar(source, @path)))
          end
        end
      end

      # @rbs (Grammar::Symbol symbol, String rhs) -> report
      def addition(symbol, rhs)
        rule = "#{symbol.name}: #{rhs}"
        grammar = @pipeline.build_grammar("#{@source}\n#{rule} ;\n", @path)
        unless grammar.rules.size == @old_graph.rules.size + 1 && grammar.rules.last&.lhs&.name == symbol.name
          raise ArgumentError, "--add expects one alternative"
        end
        compare(grammar).merge(change: "+", rule: rule)
      end

      private

      # @rbs (Array[Grammar::Rule] rules) -> String
      def expanded(rules)
        copy = @grammar.dup
        copy.rules = rules
        io = StringIO.new
        GrammarPrinter.new(copy, mode: :full, source_path: @path).write(io)
        io.string
      end

      # @rbs (Grammar grammar) -> [States, Automaton::Graph]
      def build(grammar)
        states = @pipeline.compute_states(grammar)
        graph = Automaton::GraphBuilder.build(states, grammar, lr_type: grammar.ielr_defined? ? :ielr : :lalr,
                                             grammar_file: @path, defines: grammar.define)
        [states, graph]
      end

      # @rbs (Grammar grammar) -> report
      def compare(grammar)
        states, graph = build(grammar)
        result = Automaton::Diff::Impact.compare(@old_graph, graph, examples: true)
        changes = result[:states].count { |state| state[:table] == :changed }
        {
          verdict: result[:language][:verdict], changed_states: result[:states].size,
          table_changed: changes, annotation_only: result[:states].size - changes,
          outside_scope: result[:scope][:outside], example: result[:language][:examples].first,
          shift_reduce: [@old_states.sr_conflicts_count, states.sr_conflicts_count],
          reduce_reduce: [@old_states.rr_conflicts_count, states.rr_conflicts_count]
        }
      end
    end
  end
end
