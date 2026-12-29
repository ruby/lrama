# rbs_inline: enabled
# frozen_string_literal: true

require_relative "../../../erb"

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
            @nodes = { old: old.states_by_id, new: current.states_by_id } #: Hash[Symbol, Hash[Integer, Node]]
            @grammar = report[:grammar]
            @language = report[:language]
            @scope = report[:scope]
            @states = report[:states] #: Array[change]
          end

          # @rbs () -> String
          def text
            lines = ["--- #{@report[:old][:grammar_file]}", "+++ #{@report[:new][:grammar_file]}"]
            sections.each { |title, body| lines << "" << title; lines.concat(body) }
            @states.each do |s|
              lines << "" << "State #{label(s)}  [#{s[:status]}, table #{s[:table]}, #{s[:class]}, #{s[:in_scope] ? 'inside' : 'outside'} scope]"
              lines.concat(details(s))
            end
            lines.join("\n") + "\n"
          end

          # @rbs () -> String
          def html
            file = File.expand_path("../../../../../template/impact.html.erb", File.dirname(__FILE__))
            ERB.render(file, report: @report, sections: sections, states: @states, edges: edges,
                       groups: nonterminals, formatter: self)
          end

          # @rbs (change state) -> String
          def label(state)
            "#{state[:old_report] || '-'} -> #{state[:new_report] || '-'}"
          end

          # Graph IDs also count the states left out of the parser. Show the numbers of --report.
          # @rbs (Symbol side, Integer? id) -> String
          def number(side, id)
            id ? @nodes.fetch(side).fetch(id).report_label : "-"
          end

          # @rbs (change state) -> Array[String]
          def details(state)
            lines = state[:kernel].map { |item| "  #{item}" }
            changes = state[:changes]
            changes[:transitions]&.each do |t|
              lines << "  #{t[:symbol]}: #{t[:change]} #{number(:old, t[:old_target] || t[:old_to])} -> #{number(:new, t[:new_target] || t[:new_to])}"
            end
            changes[:lookaheads]&.each do |d|
              tokens = d[:added].map { |t| "+#{t}" } + d[:removed].map { |t| "-#{t}" }
              lines << "  lookahead of #{d[:rule]}: #{tokens.join(' ')}"
            end
            %i[default_reduction resolutions conflicts].each do |key|
              lines << "  #{key}: #{changes[key]}" if changes[key]
            end
            lines << "  why: #{state[:explanation]}" if state[:explanation]
            lines
          end

          private

          # @rbs () -> Hash[String, change]
          def nonterminals
            groups = {} #: Hash[String, change]
            names = (@old.symbols + @new.symbols).select { |s| s.kind == :nterm }.map(&:name).uniq
            @states.each_with_index do |state, i|
              state[:kernel].map { |item| names.find { |s| item.start_with?("#{s}: ") } }.compact.uniq.each do |name|
                group = groups[name] ||= { states: [], uses: [] }
                group[:states] << i
              end
            end
            (Array(@old.rule_info) + Array(@new.rule_info)).each do |rule|
              next unless (group = groups[rule.lhs])
              group[:uses] |= rule.rhs.select { |s| groups.key?(s) && s != rule.lhs }
            end
            groups
          end

          # @rbs () -> Hash[[String, Symbol, Integer], Array[Integer]]
          def edges
            old = {} #: Hash[Integer, Integer]
            current = {} #: Hash[Integer, Integer]
            @states.each_with_index do |s, i|
              old[s[:old]] = i if s[:old]
              current[s[:new]] = i if s[:new]
            end
            groups = {} #: Hash[[String, Symbol, Integer], Array[Integer]]
            @states.each_with_index do |s, i|
              s[:changes][:transitions]&.each do |edge|
                target = edge[:new_target] || edge[:new_to]
                dest = target ? current[target] : old[edge[:old_target] || edge[:old_to]]
                next unless dest
                (groups[[edge[:symbol], edge[:change], dest]] ||= []) << i
              end
            end
            groups
          end

          # @rbs () -> Hash[String, Array[String]]
          def sections
            {
              "Grammar" => grammar,
              "Automaton and tables" => tables,
              "Accepted inputs" => language,
              "Scope check" => scope,
            }
          end

          # @rbs () -> Array[String]
          def grammar
            lines = ["  edited nonterminals: #{@grammar[:edited].join(', ')}"]
            @grammar[:rules][:added].each { |key| lines << "  + #{key}" }
            @grammar[:rules][:removed].each { |key| lines << "  - #{key}" }
            %i[nullable_changed first_changed follow_changed].each do |name|
              values = @grammar[name]
              lines << "  #{name.to_s.split('_').first.upcase} changed: #{values.empty? ? 'none' : values.join(', ')}"
            end
            @grammar[:attributes].each { |name, keys| lines << "  #{name} changed: #{keys.join(', ')}" }
            lines
          end

          # @rbs () -> Array[String]
          def tables
            s = @report[:summary]
            old = s[:old_conflicts]
            current = s[:new_conflicts]
            changed = @states.count { |e| e[:table] == :changed && e[:status] == :changed }
            same = @states.count { |e| e[:table] == :same }
            [
              "  states: #{s[:old_states]} -> #{s[:new_states]}, table row changed #{changed}, annotation only #{same}",
              "  conflicts: S/R #{old[:shift_reduce]} -> #{current[:shift_reduce]}, R/R #{old[:reduce_reduce]} -> #{current[:reduce_reduce]}",
            ]
          end

          # @rbs () -> Array[String]
          def language
            lines = ["  verdict: #{@language[:verdict]} (#{@language[:mode]})",
                     "  Checks shift and reduction sequences, excluding error recovery and action bodies."]
            @language[:renames].each { |a, b| lines << "  renamed: #{a} -> #{b}" }
            @language[:paired]&.each { |a, b| lines << "  paired: #{a} -> #{b}" }
            @language[:ignored_old]&.each { |rule| lines << "  ignored in OLD: #{rule}" }
            @language[:ignored_new]&.each { |rule| lines << "  ignored in NEW: #{rule}" }
            lines.concat(direction("OLD to NEW", @language[:forward], :old, :new))
            lines.concat(direction("NEW to OLD", @language[:reverse], :new, :old))
            @language[:examples]&.each do |e|
              lines << "  example: #{e[:tokens].join(' ')} (OLD #{e[:old]}, NEW #{e[:new]}, first difference at action #{e[:first_difference]})"
            end
            lines << "  lookahead timing changes: #{@language[:timing].size}"
            @language[:timing].each do |t|
              lines << "  state #{number(:old, t[:old_id])} -> #{number(:new, t[:new_id])}: #{t[:reads_before_reduce]} reads before reducing #{t[:rule]}#{' [has action]' if t[:action]}"
            end
            lines
          end

          # @rbs (String title, Array[change] violations, Symbol source, Symbol target) -> Array[String]
          def direction(title, violations, source, target)
            return ["  #{title}: proved on the tables"] if violations.empty?
            groups = violations.group_by { |v| [v[:source], v[:target]] }
            lines = ["  #{title}: not proved (#{groups.size} state pairs)"]
            groups.each_value do |group|
              v = group.first
              lines << "    state #{number(source, v[:source])} / #{number(target, v[:target])} on #{v[:symbol]}: #{v[:expected]} / #{v[:actual]}"
            end
            lines
          end

          # @rbs () -> Array[String]
          def scope
            [
              "  scope: #{@scope[:declared].join(', ')}",
              "  edited outside: #{@scope[:edited_outside].join(', ')}",
              "  inside: #{@scope[:inside]}, outside: table row changed #{@scope[:outside]}, annotation only #{@scope[:annotation_only]}",
              "  result: #{@scope[:ok] ? 'OK' : 'OUTSIDE CHANGES FOUND'}",
            ]
          end
        end
      end
    end
  end
end
