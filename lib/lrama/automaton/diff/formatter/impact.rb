# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  module Automaton
    module Diff
      module Formatter
        class Impact
          # @rbs (change report, Graph old, Graph current) -> void
          def initialize(report, old, current)
            @report = report
            @old = old
            @new = current
            @labels = { old: old.state_labels, new: current.state_labels }
            @grammar = report[:grammar]
            @scope = report[:scope]
            @states = report[:states] #: Array[change]
          end

          # @rbs () -> String
          def text
            lines = ["--- #{@report[:old][:grammar_file]}", "+++ #{@report[:new][:grammar_file]}"]
            sections.each { |title, body| lines << "" << title; lines.concat(body) }
            lines.join("\n") + "\n"
          end

          # @rbs (change state) -> String
          def label(state)
            "#{state[:old_report] || '-'} -> #{state[:new_report] || '-'}"
          end

          # @rbs (Symbol side, Integer? id) -> String
          def number(side, id)
            id ? @labels.fetch(side).fetch(id) : "-"
          end

          # @rbs (change state) -> Array[String]
          def details(state)
            lines = state[:kernel].map { |item| "  #{item}" }
            changes = state[:changes]
            changes[:transitions]&.each do |edge|
              from = number(:old, edge[:old_target] || edge[:old_to])
              to = number(:new, edge[:new_target] || edge[:new_to])
              lines << "  #{edge[:symbol]}: #{edge[:change]} #{from} -> #{to}"
            end
            changes[:lookaheads]&.each do |delta|
              tokens = delta[:added].map { |t| "+#{t}" } + delta[:removed].map { |t| "-#{t}" }
              lines << "  lookahead of #{delta[:rule]}: #{tokens.join(' ')}"
            end
            lines << "  why: #{state[:explanation]}" if state[:explanation]
            %i[default_reduction resolutions conflicts].each do |key|
              lines << "  #{key}: #{changes[key]}" if changes[key]
            end
            lines
          end

          private

          # @rbs () -> Hash[String, Array[String]]
          def sections
            result = { "Impact" => summary }
            outside = @states.reject { |s| s[:in_scope] }
            unless outside.empty?
              result["Outside scope"] = outside.flat_map do |s|
                ["  State #{label(s)} [#{s[:status]}, table #{s[:table]}, #{s[:class]}]", *details(s)]
              end
            end
            result["Changed states by nonterminal"] = groups unless @states.empty?
            result
          end

          # @rbs () -> Array[String]
          def summary
            inside = @states.select { |s| s[:in_scope] }.group_by { |s| s[:status] }.transform_values(&:size)
            lines = [
              "  edited         #{list(@grammar[:edited])}",
              "  scope          #{list(@scope[:declared])} (#{@scope[:total]} of #{@report[:summary][:new_states]} states in NEW)",
              "  outside scope  table rows changed #{@scope[:outside]}, annotation only #{@scope[:annotation_only]}",
              "  inside scope   #{list(inside.map { |status, count| "#{count} #{status}" })}",
            ]
            lines << "  edited outside scope: #{list(@scope[:edited_outside])}" unless @scope[:edited_outside].empty?
            @grammar[:attributes].each { |key, items| lines << "  #{key} changed: #{list(items)}" }
            lines
          end

          # @rbs (Array[String] values) -> String
          def list(values)
            values.empty? ? "none" : values.join(", ")
          end

          # @rbs () -> Array[String]
          def groups
            counts = @states.flat_map { |s| s[:owners] }.group_by(&:itself).transform_values(&:size)
            counts.sort_by { |name, count| [-count, name] }.map { |name, count| "  #{name}  #{count}" }
          end
        end
      end
    end
  end
end
