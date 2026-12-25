# frozen_string_literal: true

require_relative "spec"

module PslrConformance
  # The rule set R of %lex-prec (Definitions 3.2.2 to 3.2.4), and the lexical ties of
  # Definitions 3.3.1 to 3.3.3. Every answer is written straight from the definitions.
  class LexicalRules
    class Contradiction < StandardError; end

    # operator => [names the winner of an identity conflict, rule for length conflicts]
    MEANING = {
      "<-" => [true, nil], "-~" => [false, :longest], "<~" => [true, :longest], "-<" => [false, :token],
      "<<" => [true, :token], "-s" => [false, :shortest], "<s" => [true, :shortest]
    }.freeze

    Pair = Struct.new(:left, :operator, :right, :declaration)

    attr_reader :spec, :pairs

    def initialize(spec)
      @spec = spec
      @pairs = spec.prec_declarations.each_with_index.flat_map do |(left, operator, right), i|
        spec.expand(left).product(spec.expand(right)).map { |l, r| Pair.new(l, operator, r, i) }
      end
      # A token has no identity conflict with itself, and `-<` needs two tokens.
      @self_pairs, @pairs = @pairs.partition { |p| p.left == p.right && !%w[-~ -s].include?(p.operator) }
      @beats = {}
    end

    # The rules by which a match of `a` beats a match of `b`, where `order` is the
    # comparison of the length of a's lexeme with that of b's.
    def winning_rules(a, b, order)
      @beats[[a, b, order]] ||= begin
        found = @pairs.select { |p| wins?(p, a, b, order) }
        # Definition 3.2.2. The declarer can only override it by `t -s t`.
        found << :default if a == b && order > 0 && found.empty? && !autolength_shortest?(a)
        found
      end
    end

    def wins?(pair, a, b, order)
      identity, length = MEANING[pair.operator]
      named = pair.right == a && pair.left == b
      return a != b && identity && named if order.zero?
      return named if length == :token
      related = named || (pair.left == a && pair.right == b)
      related && order == { longest: 1, shortest: -1 }[length]
    end

    def beats?(a, b, order)
      !winning_rules(a, b, order).empty?
    end

    # Declarations by which two matches beat each other. The dissertation gives no rule
    # for them, so that a generator must not choose silently (decision D-04).
    def contradictions
      names = @spec.tokens.map(&:name)
      found = names.repeated_combination(2).flat_map do |a, b|
        [0, 1, -1].select { |order| !(a == b && order.zero?) && beats?(a, b, order) && beats?(b, a, -order) }
                  .map { |order| [a, b, order.zero? ? :identity : :length] }
      end
      found.uniq
    end

    # Pairs such as `A <~ A`, which mean nothing (Definitions 3.2.3 and 3.2.4)
    def explicit_self_pairs
      @self_pairs - self_pairs_from_sets
    end

    # The same pair can come from a set which has the other operand. The dissertation does
    # not mention it (decision D-05).
    def self_pairs_from_sets
      @self_pairs.select do |p|
        @spec.prec_declarations[p.declaration].values_at(0, 2).any? { |o| o == "yyall" || @spec.symbol_sets.key?(o) }
      end
    end

    # Whether some input has matches for both tokens (a pairwise conflict).
    def conflicting?(a, b)
      conflicts.include?([a, b].sort)
    end

    # Definition 3.3.1: the reflexive, symmetric and transitive closure of %lex-tie.
    # Operands which are sets only tie pairs which conflict.
    def ties
      @ties ||= begin
        groups = @spec.tokens.map { |t| [t.name, [t.name]] }.to_h
        tied_pairs.each do |a, b|
          next if groups[a].equal?(groups[b])
          merged = groups[a] | groups[b]
          merged.each { |name| groups[name] = merged }
        end
        groups
      end
    end

    def tied?(a, b)
      ties[a].include?(b)
    end

    def no_tie?(a, b)
      @no_ties ||= decisions.select { |_, (kind, _)| kind == :no_tie }.keys
      @no_ties.include?([a, b].sort)
    end

    # Whether declarations disagree for which the dissertation has no rule: two of the same
    # specificity, or %lex-no-tie for a set and the closure of others (decision D-05)
    def tie_disagreement?
      @spec.tie_declarations.any? { |_, operands| operands.combination(2).any? { |l, r| disagreement?(l, r) } } || untied_but_tied?(0..2)
    end

    # Whether %lex-no-tie names two tokens which are tied through others. That is not allowed.
    def no_tie_contradicted?
      untied_but_tied?(3..3)
    end

    # Definition 3.3.2 without the layout tokens of section 3.6.
    def with_ties(names)
      names.flat_map { |n| n == Spec::END_TOKEN ? [n] : ties[n] }.uniq
    end

    private

    def autolength_shortest?(token)
      @pairs.any? { |p| p.left == token && p.right == token && p.operator == "-s" }
    end

    def conflicts
      @conflicts ||= begin
        dfa = @spec.dfa
        found = {}
        # `seen` is the set of tokens which matched a shorter prefix.
        visited = {}
        queue = [[0, 0]]
        until queue.empty?
          state, seen = node = queue.shift
          next if visited[node]
          visited[node] = true
          dfa.transitions[state].compact.uniq.each do |target|
            now = dfa.accepts[target]
            names(now).each { |a| names(seen | now).each { |b| found[[a, b].sort] = true if a != b } }
            queue << [target, seen | now]
          end
        end
        found
      end
    end

    def names(mask)
      @spec.tokens.each_index.select { |i| mask[i] == 1 }.map { |i| @spec.tokens[i].name }
    end

    # The most specific declaration decides for each pair: two tokens (3), a token and a
    # set (2), two sets (1), yyall twice (0).
    # => { pair => [:tie or :no_tie, specificity] }
    def decisions
      @decisions ||= begin
        found = {}
        @spec.tie_declarations.each do |kind, operands|
          operands.combination(2) do |left, right|
            level = specificity(left, right)
            @spec.expand(left).product(@spec.expand(right)) do |a, b|
              next if a == b || (level < 3 && !conflicting?(a, b))
              pair = [a, b].sort
              found[pair] = [kind, level] if found[pair].nil? || found[pair][1] < level
            end
          end
        end
        found
      end
    end

    def untied_but_tied?(levels)
      decisions.any? { |(a, b), (kind, level)| kind == :no_tie && levels.cover?(level) && tied?(a, b) }
    end

    def disagreement?(left, right)
      level = specificity(left, right)
      @spec.expand(left).product(@spec.expand(right)).any? do |a, b|
        kinds = @spec.tie_declarations.select do |_, operands|
          operands.combination(2).any? do |l, r|
            specificity(l, r) == level && [[a, b], [b, a]].any? { |x, y| @spec.expand(l).include?(x) && @spec.expand(r).include?(y) }
          end
        end
        a != b && kinds.map(&:first).uniq.size > 1
      end
    end

    def specificity(left, right)
      set = [left, right].map { |o| o == "yyall" || @spec.symbol_sets.key?(o) }
      return 3 if set.none?
      return 2 unless set.all?
      left == "yyall" && right == "yyall" ? 0 : 1
    end

    def tied_pairs
      decisions.select { |_, (kind, _)| kind == :tie }.keys
    end
  end
end
