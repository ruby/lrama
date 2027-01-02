# rbs_inline: enabled
# frozen_string_literal: true

require_relative "dot"
require_relative "impact"

module Lrama
  module Automaton
    module Diff
      module Formatter
        class ImpactDot < Impact
          # @rbs () -> String
          def render
            lines = ["digraph impact {", "  rankdir=LR;", "  node [shape=box];"]
            ids = {} #: Hash[Integer, Integer]
            node_groups.each do |members|
              index = members.fetch(0)
              members.each { |i| ids[i] = index }
              lines << node(index, members.size)
            end
            transitions.each do |(symbol, kind, dest), sources|
              sources.map { |i| ids.fetch(i) }.uniq.each do |from|
                lines << %(  s#{from} -> s#{ids.fetch(dest)} [label="#{Dot.escape(symbol)} (#{kind})"];)
              end
            end
            lines.concat(lookbacks(ids))
            (lines << "}").join("\n") + "\n"
          end

          private

          # @rbs () -> Array[Array[Integer]]
          def node_groups
            indices = @states.each_index.to_a
            return indices.map { |i| [i] } if indices.size <= 60

            indices.group_by do |i|
              state = @states.fetch(i)
              next i unless state[:status] == :changed

              [state[:in_scope], state[:table], state[:class], state[:changes][:transitions], state[:changes][:lookaheads]]
            end.values
          end

          # @rbs (Integer index, Integer count) -> String
          def node(index, count)
            state = @states.fetch(index)
            color = state[:in_scope] ? "blue" : (state[:table] == :same ? "orange" : "red")
            scope = state[:in_scope] ? "inside" : "outside"
            title = "#{label(state)}  [#{state[:status]}, #{scope} scope, table #{state[:table]}]"
            title = "#{count} states, e.g. #{title}" if count > 1
            items = state[:kernel].first(3)
            items << "..." if state[:kernel].size > 3
            text = [title, *items].map { |s| Dot.escape(s) }.join("\\l")
            %(  s#{index} [label="#{text}\\l", color="#{color}"];)
          end

          # @rbs (Hash[Integer, Integer] ids) -> Array[String]
          def lookbacks(ids)
            lines = [] #: Array[String]
            @states.each_with_index do |state, i|
              origin = state[:lookback]
              next unless origin && state[:table] == :same

              index = source(origin)
              if index
                from = "s#{ids.fetch(index)}"
              else
                side = origin[:side]
                from = "#{side}#{origin[:state]}"
                lines << %(  #{from} [label="#{side.to_s.upcase} state #{number(side, origin[:state])}", color="gray"];)
              end
              lines << %(  #{from} -> s#{ids.fetch(i)} [label="via #{Dot.escape(origin[:via])}", color="orange", style="dashed"];)
            end
            lines.uniq
          end
        end
      end
    end
  end
end
