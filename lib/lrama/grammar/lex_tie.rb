# rbs_inline: enabled
# frozen_string_literal: true

require "set"

module Lrama
  class Grammar
    # Stores PSLR lexical ties and explicit no-tie declarations.
    #
    # Lexical ties expand acc(sp); they never resolve a scanner conflict by
    # themselves. Conflict selection is still handled by %lex-prec.
    class LexTie
      class OperandGroup
        attr_reader :names #: Array[String]
        attr_reader :kind #: ::Symbol

        # @rbs (names: Array[String], kind: ::Symbol) -> void
        def initialize(names:, kind:)
          @names = names
          @kind = kind
        end
      end

      class Declaration
        attr_reader :kind #: ::Symbol
        attr_reader :groups #: Array[OperandGroup]
        attr_reader :lineno #: Integer

        # @rbs (kind: ::Symbol, groups: Array[OperandGroup], lineno: Integer) -> void
        def initialize(kind:, groups:, lineno:)
          @kind = kind
          @groups = groups
          @lineno = lineno
        end
      end

      class Decision
        attr_reader :kind #: ::Symbol
        attr_reader :specificity #: Integer
        attr_reader :lineno #: Integer

        # @rbs (kind: ::Symbol, specificity: Integer, lineno: Integer) -> void
        def initialize(kind:, specificity:, lineno:)
          @kind = kind
          @specificity = specificity
          @lineno = lineno
        end
      end

      attr_reader :ties #: Hash[String, Set[String]]
      attr_reader :no_ties #: Set[[String, String]]
      attr_reader :declarations #: Array[Declaration]

      # @rbs () -> void
      def initialize
        @ties = {}
        @no_ties = Set.new
        @declarations = []
      end

      # @rbs (String left, String right) -> void
      def add_tie(left, right)
        left_set = tied_names(left)
        right_set = tied_names(right)
        merged = left_set | right_set

        merged.each do |name|
          @ties[name] = merged.dup
        end
      end

      # @rbs (String left, String right) -> void
      def add_no_tie(left, right)
        @no_ties << pair_key(left, right)
      end

      # @rbs (groups: Array[OperandGroup], ?lineno: Integer) -> void
      def add_tie_declaration(groups:, lineno: 0)
        @declarations << Declaration.new(kind: :tie, groups: groups, lineno: lineno)
      end

      # @rbs (groups: Array[OperandGroup], ?lineno: Integer) -> void
      def add_no_tie_declaration(groups:, lineno: 0)
        @declarations << Declaration.new(kind: :no_tie, groups: groups, lineno: lineno)
      end

      # @rbs (Array[String] token_names, Set[[String, String]] conflict_pairs) -> void
      def finalize!(token_names, conflict_pairs)
        decisions = {} #: Hash[[String, String], Decision]
        conflicts = Set.new #: Set[[String, String]]

        @declarations.each do |declaration|
          declaration_pairs(declaration, token_names, conflict_pairs).each do |pair, specificity|
            current = decisions[pair]
            if current.nil? || current.specificity < specificity
              decisions[pair] = Decision.new(kind: declaration.kind, specificity: specificity, lineno: declaration.lineno)
              conflicts.delete(pair)
            elsif current.specificity == specificity && current.kind != declaration.kind
              conflicts << pair
            end
          end
        end

        if pair = conflicts.first
          raise "%lex-tie and %lex-no-tie conflict for #{pair.join(' ')}."
        end

        rebuild_relations(token_names, decisions)
      end

      # @rbs (String name) -> Set[String]
      def tied_names(name)
        @ties[name]&.dup || Set[name]
      end

      # @rbs (String left, String right) -> bool
      def tied?(left, right)
        @ties.key?(left) ? @ties.fetch(left).include?(right) : left == right
      end

      # @rbs (String left, String right) -> bool
      def no_tie?(left, right)
        @no_ties.include?(pair_key(left, right))
      end

      # @rbs () -> Array[[String, String]]
      def no_ties_conflicting_with_ties
        @no_ties.select do |left, right|
          tied?(left, right)
        end
      end

      private

      # @rbs (Declaration declaration, Array[String] token_names, Set[[String, String]] conflict_pairs) -> Array[[[String, String], Integer]]
      def declaration_pairs(declaration, token_names, conflict_pairs)
        pairs = [] #: Array[[[String, String], Integer]]

        declaration.groups.combination(2) do |left_group, right_group|
          next unless left_group && right_group

          specificity = group_specificity(left_group, right_group)
          left_names = names_for_group(left_group, token_names)
          right_names = names_for_group(right_group, token_names)

          left_names.product(right_names) do |left, right|
            next if left == right

            pair = pair_key(left, right)
            next if specificity < 3 && !conflict_pairs.include?(pair)

            pairs << [pair, specificity]
          end
        end

        pairs
      end

      # @rbs (OperandGroup group, Array[String] token_names) -> Array[String]
      def names_for_group(group, token_names)
        return token_names if group.kind == :all

        group.names
      end

      # @rbs (OperandGroup left, OperandGroup right) -> Integer
      def group_specificity(left, right)
        return 3 if left.kind == :token && right.kind == :token
        return 0 if left.kind == :all && right.kind == :all
        return 2 if left.kind == :token || right.kind == :token

        1
      end

      # @rbs (Array[String] token_names, Hash[[String, String], Decision] decisions) -> void
      def rebuild_relations(token_names, decisions)
        parents = {} #: Hash[String, String]
        token_names.each {|name| parents[name] = name }

        # Process no-ties before ties at the same specificity. Only a path
        # made entirely of stronger edges can override a no-tie.
        overridden = Set.new #: Set[[String, String]]
        ordered = decisions.sort_by { |_, decision| [-decision.specificity, decision.kind == :tie ? 1 : 0] }
        ordered.each do |pair, decision|
          left, right = pair
          if decision.kind == :tie
            union(parents, left, right)
          elsif parents.key?(left) && parents.key?(right) && root(parents, left) == root(parents, right)
            overridden << pair
          end
        end

        @ties = {}
        parents.keys.group_by { |name| root(parents, name) }.each_value do |names|
          group = names.to_set.freeze
          names.each { |name| @ties[name] = group }
        end

        @no_ties = Set.new
        decisions.each do |pair, decision|
          next unless decision.kind == :no_tie && !overridden.include?(pair)

          if tied?(pair[0], pair[1])
            raise "%lex-no-tie #{pair[0]} #{pair[1]} conflicts with an existing %lex-tie closure."
          end
          @no_ties << pair
        end
      end

      # @rbs (Hash[String, String] parents, String name) -> String
      def root(parents, name)
        parents[name] ||= name
        while parents[name] != name
          parents[name] = parents[parents[name]]
          name = parents[name]
        end
        name
      end

      # @rbs (Hash[String, String] parents, String left, String right) -> void
      def union(parents, left, right)
        left_root = root(parents, left)
        right_root = root(parents, right)
        return if left_root == right_root

        parents[right_root] = left_root
      end

      # @rbs (String left, String right) -> [String, String]
      def pair_key(left, right)
        left <= right ? [left, right] : [right, left]
      end
    end
  end
end
