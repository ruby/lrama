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
            @language = report[:language]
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
            if @language[:verdict] == "renamed"
              result["Renamed nonterminals"] = @language[:renames].map { |old, current| "  #{old} -> #{current}" }
              return result
            end
            outside = @states.reject { |s| s[:in_scope] }
            unless outside.empty?
              result["Outside scope"] = outside.flat_map do |s|
                ["  State #{label(s)} [#{s[:status]}, table #{s[:table]}, #{s[:class]}]", *details(s)]
              end
            end
            result["Parser actions"] = actions
            if (reference = @language[:reference])
              result["Structural comparison (advisory)"] = structural(reference)
            end
            result["Examples of inputs parsed differently"] = examples unless Array(@language[:examples]).empty?
            result["Changed states by nonterminal"] = groups unless @states.empty?
            result
          end

          # @rbs () -> Array[String]
          def summary
            inside = @states.select { |s| s[:in_scope] }.group_by { |s| s[:status] }.transform_values(&:size)
            lines = [
              "  verdict        #{@language[:verdict]}",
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

          # @rbs (change reference) -> Array[String]
          def structural(reference)
            lines = ["  #{reference[:verdict]} (#{reference[:mode]}), ignoring the reductions listed below"]
            reference[:paired].each { |a, b| lines << "  paired: #{a} -> #{b}" unless a == b }
            reference[:ignored_old].each { |rule| lines << "  ignored in OLD: #{rule}" }
            reference[:ignored_new].each { |rule| lines << "  ignored in NEW: #{rule}" }
            lines
          end

          # @rbs () -> Array[String]
          def examples
            @language[:examples].flat_map do |example|
              tokens = example[:tokens]
              [
                "  example: #{tokens.empty? ? '%empty' : tokens.join(' ')}",
                "    first difference at action #{example[:first_difference]}",
                "    OLD: #{example[:old_action]} (#{example[:old]})",
                "    NEW: #{example[:new_action]} (#{example[:new]})",
              ]
            end
          end

          # @rbs () -> Array[String]
          def actions
            lines = ["  Compares token sequences, excluding error recovery and action bodies."]
            lines.concat(direction("OLD to NEW", @language[:forward], :old, :new))
            lines.concat(direction("NEW to OLD", @language[:reverse], :new, :old))
            lines << "  lookahead timing changes: #{@language[:timing].size}"
            @language[:timing].each do |t|
              pair = "#{number(:old, t[:old_id])} -> #{number(:new, t[:new_id])}"
              lines << "  State #{pair}: #{t[:reads_before_reduce]} reads before reducing #{t[:rule]}#{' [has action]' if t[:action]}"
            end
            lines
          end

          # @rbs (String title, Array[change] violations, Symbol source, Symbol target) -> Array[String]
          def direction(title, violations, source, target)
            return ["  #{title}: proved on the tables"] if violations.empty?

            groups = violations.group_by { |v| [v[:source], v[:target]] }
            lines = ["  #{title}: not proved (#{groups.size} state pairs)"]
            groups.values.first(5).each do |group|
              v = group.first
              pair = "#{number(source, v[:source])} / #{number(target, v[:target])}"
              lines << "    state #{pair} on #{v[:symbol]}: #{v[:expected]} / #{v[:actual]}"
            end
            lines << "    ... #{groups.size - 5} more pairs in JSON" if groups.size > 5
            lines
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
