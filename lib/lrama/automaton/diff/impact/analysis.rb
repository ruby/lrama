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
            @old_nodes = @old.nodes.select { |_, node| node.report_id }
            @new_nodes = @new.nodes.select { |_, node| node.report_id }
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

          # @rbs (Symbol mode, bool examples, bool lookaheads) -> change
          def report(mode, examples, lookaheads)
            language = Simulation.new(@old, @new, mode: mode).compare
            if examples
              language[:examples] = Examples.new(@old, @new).find(language)
            end
            if lookaheads
              @before = Lookaheads.new(@old)
              @after = Lookaheads.new(@new)
            end
            states = @result.states.map { |s| state_change(s) }.compact
            {
              format: "lrama-impact", format_version: 1,
              old: @result.old_meta.to_h, new: @result.new_meta.to_h,
              grammar: grammar_changes, summary: summary(states), states: states,
              language: language.merge(mode: mode), scope: check_scope(states),
            }
          end

          private

          # @rbs (Array[change] states) -> change
          def summary(states)
            counts = states.group_by { |s| s[:status] }.transform_values(&:size)
            counts[:unchanged] = @old_nodes.size - states.count { |s| s[:old] }
            {
              old_states: @old_nodes.size, new_states: @new_nodes.size, by_status: counts,
              old_conflicts: Comparator.conflict_counts(@old_nodes.values),
              new_conflicts: Comparator.conflict_counts(@new_nodes.values),
            }
          end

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
            a = @old_nodes[state.old_id] if state.old_id
            b = @new_nodes[state.new_id] if state.new_id
            node = b || a
            return unless node

            if a && b
              same = same_row?(a.id, b.id)
              changes = state.changes.dup
              delta = lookahead_changes(a.id, b.id)
              changes[:lookaheads] = delta unless delta.empty?
              return if same && changes.empty?
              status = :changed
            else
              same = false
              status = unmatched_status(state, a)
              changes = { transitions: transitions(node, status) }
            end
            entry = describe(a, b, changes)
            entry[:kernel] = node.kernel
            entry[:status] = status
            entry[:table] = same ? :same : :changed
            explain(entry, changes[:lookaheads]) if changes[:lookaheads]
            entry
          end

          # @rbs (Node? a, Node? b, change changes) -> change
          def describe(a, b, changes)
            owners = Array(a&.items) | Array(b&.items)
            {
              old: a&.id, new: b&.id, old_report: a&.report_id, new_report: b&.report_id,
              class: category(owners, changes), in_scope: !(owners & @scope).empty?, changes: changes,
            }
          end

          # @rbs (StateDiff state, Node? old) -> Symbol
          def unmatched_status(state, old)
            return state.status if [:merged, :split].include?(state.status)
            old ? :removed : :added
          end

          # @rbs (Node node, Symbol status) -> Array[change]
          def transitions(node, status)
            node.transitions.map do |edge|
              if [:removed, :merged].include?(status)
                { symbol: edge.symbol, change: :removed, old_to: edge.table_target }
              else
                { symbol: edge.symbol, change: :added, new_to: edge.table_target }
              end
            end
          end

          # @rbs (Array[String] owners, change changes) -> Symbol
          def category(owners, changes)
            return :direct unless (owners & @edited).empty?
            return :context if changes.empty? || changes[:kernel] || changes[:transitions]
            changes[:lookaheads] ? :lookahead : :resolution
          end

          # @rbs (Integer a, Integer b) -> Array[change]
          def lookahead_changes(a, b)
            return [] unless @before && @after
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

              side = token ? :new : :old
              table = token ? @new : @old
              entry[:lookback] = { side: side, state: path[1], via: table.rules.fetch(delta[:rule]).lhs }
              entry[:explanation] = "#{side.to_s.upcase}: #{path[0]}"
              @remaining -= 1
              break
            end
          end
        end
      end
    end
  end
end
