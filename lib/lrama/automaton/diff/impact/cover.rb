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

          START = Pair.new(source: 0, target: 0, width: 1).freeze #: Pair

          # Compare selected parser paths only. Cover construction also needs disabled edges.
          # A policy may enqueue more pairs when the last pending pair is processed.
          # @rbs (Table source, Table target, Array[Pair] queue) { (Pair, Row, Row) -> void } -> void
          def self.traverse(source, target, queue)
            queue << START
            while (pair = queue.shift)
              yield pair, source.rows.fetch(pair.source), target.rows.fetch(pair.target || raise)
            end
          end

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
            @start = START
            @edges = {}
            @goto_ids = {}
            @origins_by_id = [] #: Array[Pair]
            @lookback = {}
            @symbols_by_id = []
            @pairs = [@start]
            seen = { @start => @start }
            @pairs.each do |pair|
              row = @edges[pair] = {} #: edges
              source.nodes.fetch(pair.source).transitions.each do |edge|
                dest = yield pair, edge.symbol, edge.table_target, edge.to
                row[edge.symbol] = seen.fetch(dest) do
                  @pairs << dest
                  seen[dest] = dest
                end
                next unless edge.kind == :goto
                (@goto_ids[pair] ||= {})[edge.symbol] = @origins_by_id.size
                @origins_by_id << pair
                @symbols_by_id << edge.symbol
              end
            end
            @follow = compute_follow
            @goto_ids.clear
          end

          # @rbs (Pair pair, String symbol) -> Pair
          def step(pair, symbol)
            @edges.fetch(pair).fetch(symbol)
          end

          # @rbs (Pair pair, String key) -> Array[Pair]
          def origins(pair, key)
            (@lookback.dig(pair, key) || []).map { |id| @origins_by_id.fetch(id) }
          end

          # Eliminated unit rules bypass LR paths. Check every token for those rows.
          # @rbs (Pair pair, ?Row? fallback) { (String, String) -> void } -> void
          def reductions(pair, fallback = nil)
            if fallback
              return @source.terms.each do |token|
                key = fallback.action(token)
                yield key, token if key.is_a?(String)
              end
            end
            @lookback[pair]&.each do |key, ids|
              bits = ids.reduce(0) { |set, id| set | @follow.fetch(id) }
              Bitmap.each(bits) { |index| yield key, @source.terms.fetch(index) }
            end
          end

          private

          # @rbs () -> Array[Integer]
          def compute_follow
            @direct = @source.direct_reads
            read = [] #: Array[Integer]
            @reads = [] #: links
            @includes = [] #: links
            @goto_ids.each do |pair, ids|
              ids.each do |name, id|
                dest = step(pair, name)
                read[id] = direct.fetch(dest.source)
                reads[id] = @goto_ids[dest]&.select { |sym, _| @source.nullable.include?(sym) }&.values
                @source.rules_by_lhs[name]&.each { |rule| trace(pair, rule, id, includes) }
              end
            end
            Digraph.compute_bitmaps(reads, read, 0...read.size)
            Digraph.compute_bitmaps(includes, read, 0...read.size)
          end

          # @rbs (Pair pair, RuleInfo rule, Integer id, links includes) -> void
          def trace(pair, rule, id, includes)
            suffix = [] #: Array[Integer]
            rule.rhs.each do |name|
              suffix.clear unless @source.nullable.include?(name)
              child = @goto_ids.dig(pair, name)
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
