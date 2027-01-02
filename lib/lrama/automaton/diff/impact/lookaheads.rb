# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  module Automaton
    module Diff
      module Impact
        class Lookaheads
          # @rbs!
          #   type step = [Integer, Symbol, Array[String], Integer]
          #   @sets: Hash[Integer, Hash[String, Array[String]]]

          # @rbs (Table table) -> void
          def initialize(table)
            @table = table
            @cover = Cover.new(table) { |_, _, _, to| Cover::Pair.new(source: to, target: to, width: 1) }
            @sets = {}
            @pairs = @cover.pairs.map { |pair| [pair.source, pair] }.to_h
          end

          # @rbs (Integer id) -> Hash[String, Array[String]]
          def for_state(id)
            @sets[id] ||= begin
              sets = {} #: Hash[String, Array[String]]
              pair = @pairs[id]
              @cover.reductions(pair) { |rule, t| (sets[rule] ||= []) << t } if pair
              @table.nodes.fetch(id).reductions.each do |r|
                sets[r.rule] = r.lookahead if r.lookahead
              end
              sets
            end
          end

          # Follow includes edges before reads edges, as in the two passes of the LALR computation.
          # @rbs (Integer id, String rule, String token) -> [String, Integer]?
          def explain(id, rule, token)
            index = @table.terms.index(token)
            pair = @pairs[id]
            return unless pair && index

            queue = [] #: Array[step]
            @cover.lookback.dig(pair, rule)&.each { |g| queue << [g, :lookback, [rule], g] }
            seen = Set.new
            queue.each do |g, kind, path, start|
              next unless seen.add?([g, kind == :reads])
              origin = @cover.origins_by_id.fetch(g)
              name = @cover.symbols_by_id.fetch(g)
              path = path + ["#{kind} goto(#{label(origin.source)}, #{name})"]
              dest = @cover.step(origin, name).source
              if @cover.direct.fetch(dest)[index] == 1
                return [(path + ["state #{label(dest)} shifts #{token}"]).join(" -> "), @cover.origins_by_id.fetch(start).source]
              end
              @cover.includes[g]&.each { |n| queue << [n, :includes, path, start] } unless kind == :reads
              @cover.reads[g]&.each { |n| queue << [n, :reads, path, start] }
            end
            nil
          end

          private

          # @rbs (Integer id) -> String
          def label(id)
            @table.nodes.fetch(id).report_id&.to_s || "omitted"
          end
        end
      end
    end
  end
end
