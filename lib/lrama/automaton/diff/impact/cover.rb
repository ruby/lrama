# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  module Automaton
    module Diff
      module Impact
        # Split each source state by the target state reached along the same path.
        # A merged LALR state can have different valid lookaheads on those paths.
        class Cover
          Pair = Struct.new(
            :source, #: Integer
            :target, #: Integer?
            :width,  #: Integer
            keyword_init: true
          )

          # @rbs!
          #   type edges = Hash[String, Pair]
          #   type links = Array[Array[Integer]?]
          #   @edges: Hash[Pair, edges]
          #   @goto_ids: Hash[Pair, Hash[String, Integer]]
          #   @lookback: Hash[Pair, Hash[String, Array[Integer]]]

          attr_reader :start #: Pair
          attr_reader :pairs, :origins_by_id #: Array[Pair]
          attr_reader :lookback #: Hash[Pair, Hash[String, Array[Integer]]]
          attr_reader :symbols_by_id #: Array[String]
          attr_reader :reads, :includes #: links
          attr_reader :direct #: Hash[Integer, Integer]

          # @rbs (Table source) { (Pair, String, Integer, Integer) -> Pair } -> void
          def initialize(source)
            @source = source
            @start = Pair.new(source: 0, target: 0, width: 1)
            @edges = {}
            @goto_ids = {}
            @origins_by_id = [] #: Array[Pair]
            @lookback = {}
            @symbols_by_id = []
            @pairs = [@start]
            seen = { @start => @start }
            @pairs.each do |pair|
              row = @edges[pair] = {} #: edges
              ids = @goto_ids[pair] = {} #: Hash[String, Integer]
              source.nodes.fetch(pair.source).transitions.each do |edge|
                dest = yield pair, edge.symbol, edge.target || edge.to, edge.to
                unless seen.key?(dest)
                  seen[dest] = dest
                  @pairs << dest
                end
                row[edge.symbol] = seen.fetch(dest)
                next unless edge.kind == :goto
                ids[edge.symbol] = @origins_by_id.size
                @origins_by_id << pair
                @symbols_by_id << edge.symbol
              end
            end
            @follow = compute_follow
          end

          # @rbs (Pair pair, String symbol) -> Pair
          def step(pair, symbol)
            @edges.fetch(pair).fetch(symbol)
          end

          # @rbs (Pair pair, String key) -> Array[Pair]
          def origins(pair, key)
            (@lookback.dig(pair, key) || []).map { |id| @origins_by_id.fetch(id) }
          end

          # @rbs (Pair pair) { (String, String) -> void } -> void
          def reductions(pair)
            @lookback[pair]&.each do |key, ids|
              bits = ids.reduce(0) { |set, id| set | @follow.fetch(id) }
              Bitmap.each(bits) { |index| yield key, @source.terms.fetch(index) }
            end
          end

          private

          # @rbs () -> Array[Integer]
          def compute_follow
            groups = @source.rules.values.group_by(&:lhs)
            @direct = direct_reads
            read = [] #: Array[Integer]
            @reads = [] #: links
            @includes = [] #: links
            @goto_ids.each do |pair, ids|
              ids.each do |name, id|
                dest = step(pair, name)
                read[id] = direct.fetch(dest.source)
                reads[id] = @goto_ids.fetch(dest).select { |sym, _| @source.nullable.include?(sym) }.values
                groups[name]&.each { |rule| trace(pair, rule, id, includes) }
              end
            end
            Digraph.compute_bitmaps(reads, read, 0...read.size)
            Digraph.compute_bitmaps(includes, read, 0...read.size)
          end

          # @rbs () -> Hash[Integer, Integer]
          def direct_reads
            indexes = @source.terms.each_with_index.to_h
            @source.nodes.transform_values do |node|
              node.transitions.reduce(0) do |bits, edge|
                edge.kind == :shift ? bits | (1 << indexes.fetch(edge.symbol)) : bits
              end
            end
          end

          # @rbs (Pair pair, RuleInfo rule, Integer id, links includes) -> void
          def trace(pair, rule, id, includes)
            suffix = [] #: Array[Integer]
            rule.rhs.each do |name|
              suffix.clear unless @source.nullable.include?(name)
              child = @goto_ids.fetch(pair)[name]
              suffix << child if child
              dest = @edges.fetch(pair)[name]
              return unless dest # A nonproductive rule may have no LR path.
              pair = dest
            end
            suffix.each { |child| (includes[child] ||= []) << id }
            ((@lookback[pair] ||= {})[rule.key] ||= []) << id
          end
        end
      end
    end
  end
end
