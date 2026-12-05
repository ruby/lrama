# rbs_inline: enabled
# frozen_string_literal: true

require_relative "grammar_view"
require_relative "automaton"
require_relative "dfa"

module Lrama
  module ErrorSpec
    class Machine
      Pattern = Struct.new(
        :id,                  #: Integer
        :line,                #: Integer
        :lookahead,           #: Array[Integer]?
        :captures,            #: Hash[String, Integer]
        :capture_symbols,     #: Hash[String, Array[Integer]?]
        :guaranteed_captures, #: Array[String]
        :dfa                  #: Dfa
      )
      attr_reader :patterns #: Array[Array[Array[Pattern]]]

      # @rbs (GrammarView view, Syntax::Parser::Spec spec, String path) -> void
      def initialize(view, spec, path)
        @view = view
        @all = [] #: Array[Pattern]
        @patterns = spec.rules.map do |rule|
          rule.clauses.map do |clause|
            clause.patterns.map do |pattern|
              begin
                graph = Automaton.new(view)
                entry = graph.compile(pattern.expr)
                graph.warnings.uniq.each { |message| warn "#{path}:#{pattern.line}: warning: #{message}" }
                la = pattern.lookahead.flat_map do |kind, spelling|
                  kind == :first ? view.first(spelling) : [view.terminal_number(spelling)]
                end
                la = nil if pattern.lookahead.empty?
                compiled = Pattern.new(@all.size, pattern.line, la && la.uniq, graph.captures,
                                       graph.capture_symbols, bindings(pattern.expr),
                                       Dfa.new(graph, entry, view.state_count))
                @all << compiled
                compiled
              rescue ArgumentError => e
                raise ArgumentError, "#{path}:#{pattern.line}: #{e.message}"
              end
            end
          end
        end
      end

      # @rbs (Pattern pattern, Array[Integer] stack, Integer lookahead) -> Array[Array[Integer]]?
      def match(pattern, stack, lookahead)
        run(pattern, stack, lookahead)&.[](1)
      end

      # @rbs (Array[Pattern] patterns, Array[Integer] stack, Integer lookahead) -> [Pattern, Array[Array[Integer]]]?
      def match_clause(patterns, stack, lookahead)
        shortest = nil #: Integer?
        selected = nil #: [Pattern, Array[Array[Integer]]]?
        patterns.each do |pattern|
          match = run(pattern, stack, lookahead)
          next unless match
          length, captures = match
          next if shortest && shortest <= length
          shortest = length
          selected = [pattern, captures]
          break if length.zero?
        end
        selected
      end

      # @rbs () -> String
      def render_c
        require_relative "codegen/tables"
        Codegen::Tables.new(@all).render
      end

      private

      # @rbs (Pattern pattern, Array[Integer] stack, Integer lookahead) -> [Integer, Array[Array[Integer]]]?
      def run(pattern, stack, lookahead)
        return nil if pattern.lookahead && !pattern.lookahead.include?(lookahead)
        pattern.dfa.match(stack, pattern.captures.size)
      end

      # @rbs (Syntax::Parser::expression expr) -> Array[String]
      def bindings(expr)
        kind, a, b = expr #: Array[untyped]
        case kind
        when :capture then [a]
        when :seq then bindings(a) | bindings(b)
        when :alt then bindings(a) & bindings(b)
        else []
        end
      end
    end
  end
end
