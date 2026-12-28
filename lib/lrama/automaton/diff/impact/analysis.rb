# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  module Automaton
    module Diff
      module Impact
        class Analysis
          # @rbs (Graph old, Graph current, Result result, Array[String]? scope, Integer explain) -> void
          def initialize(old, current, result, scope, explain)
            @old = Table.new(old)
            @new = Table.new(current)
            @result = result
            @edited = (lhs(@old, :removed) | lhs(@new, :added)).sort
            @scope = scope || @edited
            @remaining = explain
            all = old.symbols + current.symbols
            names = all.select { |s| s.kind == :nterm }.map(&:name)
            unknown = @scope - names
            raise ArgumentError, "unknown nonterminal in --scope: #{unknown.join(', ')}" unless unknown.empty?
            @common = (old.symbols.map(&:name) & current.symbols.map(&:name)) & names
            @pairs = {} #: Hash[Integer, Integer]
            result.states.each { |s| @pairs[s.old_id] = s.new_id if s.old_id && s.new_id }
          end

          # @rbs (Symbol mode, bool examples) -> change
          def report(mode, examples)
            language = Simulation.new(@old, @new, mode: mode).compare
            if examples
              language[:examples] = Examples.new(@old, @new).find(language)
            end
            @before = Lookaheads.new(@old)
            @after = Lookaheads.new(@new)
            states = @result.states.map { |s| state_change(s) }.compact
            {
              format: "lrama-impact", format_version: 1,
              old: @result.old_meta.to_h, new: @result.new_meta.to_h,
              grammar: grammar_changes, summary: @result.summary.to_h, states: states,
              language: language.merge(mode: mode), scope: check_scope(states),
            }
          end

          private

          # @rbs (Table table, Symbol side) -> Array[String]
          def lhs(table, side)
            @result.rules.fetch(side).map { |key| table.rules.fetch(key).lhs }
          end

          # @rbs () -> change
          def grammar_changes
            {
              rules: @result.rules, symbols: @result.symbols, attributes: @result.attributes,
              edited: @edited, nullable_changed: @common.select { |s| @old.nullable.include?(s) != @new.nullable.include?(s) },
              first_changed: @common.select { |s| @old.first[s] != @new.first[s] },
              follow_changed: @common.select { |s| @old.follow[s] != @new.follow[s] },
            }
          end

          # @rbs (Array[change] states) -> change
          def check_scope(states)
            outside = states.reject { |s| s[:in_scope] }
            count = outside.count { |s| s[:table] == :changed }
            { declared: @scope, edited_outside: @edited - @scope, inside: states.size - outside.size,
              outside: count, annotation_only: outside.size - count, ok: count.zero? }
          end

          # @rbs (Integer a, Integer b) -> bool
          def same_row?(a, b)
            row = @old.rows.fetch(a).dup
            row.shifts = row.shifts.transform_values { |id| @pairs.fetch(id, -1) }
            row.gotos = row.gotos.transform_values { |id| @pairs.fetch(id, -1) }
            row == @new.rows.fetch(b)
          end

          # @rbs (StateDiff state) -> change?
          def state_change(state)
            a = @old.nodes[state.old_id] if state.old_id
            b = @new.nodes[state.new_id] if state.new_id
            nodes = [a, b].compact
            return unless nodes.any?(&:report_id)
            changes = state.changes.dup
            same = false
            if a && b
              same = same_row?(a.id, b.id)
              delta = lookahead_changes(a.id, b.id)
              changes[:lookaheads] = delta unless delta.empty?
              return if same && changes.empty?
            end
            entry = describe(state, nodes, changes, same)
            entry[:old_report] = a&.report_id
            entry[:new_report] = b&.report_id
            explain(entry, changes[:lookaheads]) if changes[:lookaheads]
            entry
          end

          # @rbs (StateDiff state, Array[Node] nodes, change changes, bool same) -> change
          def describe(state, nodes, changes, same)
            owners = nodes.flat_map { |node| Array(node.items) }
            {
              old: state.old_id, new: state.new_id, kernel: nodes.fetch(-1).kernel,
              status: state.status == :unchanged ? :changed : state.status,
              table: same ? :same : :changed, class: category(owners, changes),
              in_scope: !(owners & @scope).empty?, changes: changes,
            }
          end

          # @rbs (Array[String] owners, change changes) -> Symbol
          def category(owners, changes)
            return :direct unless (owners & @edited).empty?
            return :context if changes.empty? || changes[:kernel] || changes[:transitions]
            changes[:lookaheads] ? :lookahead : :resolution
          end

          # @rbs (Integer a, Integer b) -> Array[change]
          def lookahead_changes(a, b)
            old = @before.for_state(a)
            current = @after.for_state(b)
            (old.keys & current.keys).map do |key|
              left = old.fetch(key)
              right = current.fetch(key)
              next if left == right
              { rule: key, added: right - left, removed: left - right }
            end.compact
          end

          # @rbs (change entry, Array[change] changes) -> void
          def explain(entry, changes)
            return if entry[:in_scope] || @remaining.zero?
            changes.each do |delta|
              token = delta[:added].first
              path = if token
                @after.explain(entry[:new], delta[:rule], token)
              else
                @before.explain(entry[:old], delta[:rule], delta[:removed].first)
              end
              next unless path

              entry[:explanation] = "#{token ? 'NEW' : 'OLD'}: #{path}"
              @remaining -= 1
              break
            end
          end
        end
      end
    end
  end
end
