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
        :variants,            #: Array[Pattern]?
        :dfa                  #: Dfa
      )
      attr_reader :shifted_lengths #: Array[Array[Integer]]?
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
                                       graph.capture_symbols, bindings(pattern.expr), nil,
                                       Dfa.new(graph, entry, view.state_count))
                choices = graph.ordered ? alternatives(pattern.expr) : [pattern.expr]
                if choices.size == 1
                  @all << compiled
                else
                  compiled.variants = choices.map do |expr|
                    branch = Automaton.new(view, [], graph.captures.dup, graph.capture_symbols.dup)
                    start = branch.compile(expr)
                    variant = compiled.dup
                    variant.id = @all.size
                    variant.dfa = Dfa.new(branch, start, view.state_count)
                    @all << variant
                    variant
                  end
                end
                compiled
              rescue ArgumentError => e
                raise ArgumentError, "#{path}:#{pattern.line}: #{e.message}"
              end
            end
          end
        end
        if @all.all? { |pattern| pattern.captures.empty? }
          lengths = @all.map { |pattern| pattern.dfa.shifted_lengths }.compact
          @shifted_lengths = lengths if lengths.size == @all.size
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
        Codegen::Tables.new(@all, @view, @shifted_lengths).render
      end

      private

      # @rbs (Pattern pattern, Array[Integer] stack, Integer lookahead) -> [Integer, Array[Array[Integer]]]?
      def run(pattern, stack, lookahead)
        return nil if pattern.lookahead && !pattern.lookahead.include?(lookahead)
        variants = pattern.variants
        return pattern.dfa.match(stack, pattern.captures.size) unless variants
        variants.map { |p| p.dfa.match(stack, p.captures.size) }.compact.min_by(&:first)
      end

      # An ordered repetition chooses its preferred length within one path.
      # Independent alternatives still compete on total length, including
      # when one of them contains a longest operator and another does not.
      # @rbs (Syntax::Parser::expression expr, ?bool ordered_sibling) -> Array[Syntax::Parser::expression]
      def alternatives(expr, ordered_sibling = false)
        kind, a, b = expr #: Array[untyped]
        return [expr] unless ordered_sibling || greedy?(expr)
        case kind
        when :alt
          return [expr] if fixed_width(expr)
          alternatives(a, ordered_sibling) + alternatives(b, ordered_sibling)
        when :seq
          left = alternatives(a, ordered_sibling || greedy?(b))
          right = alternatives(b, ordered_sibling || greedy?(a))
          left.product(right).map { |x, y| [:seq, x, y] }
        when :optional
          empty = [:empty] #: Syntax::Parser::expression
          [empty] + alternatives(a, ordered_sibling)
        else [expr]
        end
      end

      # @rbs (Syntax::Parser::expression expr) -> bool
      def greedy?(expr)
        nodes = expr.flatten
        nodes.include?(:longest_star) || nodes.include?(:longest_reduce)
      end

      # Equal-width alternatives leave the exact same suffix available, so
      # they can share a matcher and retain their source-order tie break.
      # @rbs (Syntax::Parser::expression expr) -> Integer?
      def fixed_width(expr)
        kind, a, b = expr #: Array[untyped]
        case kind
        when :symbol, :any then 1
        when :empty, :filter then 0
        when :capture then fixed_width(b)
        when :seq, :alt
          left = fixed_width(a)
          right = fixed_width(b)
          return unless left && right
          return left + right if kind == :seq
          left if left == right
        end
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
