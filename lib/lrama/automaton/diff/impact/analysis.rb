# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  module Automaton
    module Diff
      module Impact
        class Analysis
          # @rbs!
          #   @names: Hash[String, String]
          #   @declared: Array[String]
          #   @edited: Array[String]
          #   @scope: Array[String]

          # @rbs (Table old, Table current, Result result, Array[String]? scope) -> void
          def initialize(old, current, result, scope)
            @old = old
            @new = current
            @result = result
            symbols = (old.graph.symbols + current.graph.symbols).select { |s| s.kind == :nterm }
            @names = symbols.map { |s| [s.name, s.parameterized || s.name] }.to_h
            @prefix = /\A(#{Regexp.union(@names.keys)}): /
            @edited = (lhs(@old, :removed) | lhs(@new, :added)).sort
            @declared = scope || names(@edited)
            unknown = @declared - @names.keys - @names.values
            raise ArgumentError, "unknown nonterminal in --scope: #{unknown.join(', ')}" unless unknown.empty?

            @scope = scope ? @names.select { |k, v| scope.include?(k) || scope.include?(v) }.keys : @edited
          end

          # @rbs (bool lookaheads, bool examples, Integer? explain, bool actions) -> change
          def report(lookaheads, examples, explain, actions)
            simulation = Simulation.new(@old, @new)
            language = simulation.compare
            attributes = @result.attributes
            if language[:verdict] == "renamed"
              attributes = Comparator.attributes(@old.graph, @new.graph, actions, simulation.renaming.rules, language[:renames])
            end
            language[:examples] = Examples.new(@old, @new).find(language) if examples
            if lookaheads
              @before = Lookaheads.new(@old)
              @after = Lookaheads.new(@new)
            end
            @remaining = explain || @result.states.size
            states = @result.states.map { |s| state_change(s) }.compact
            {
              format: "lrama-impact", format_version: 1,
              old: @result.old_meta.to_h, new: @result.new_meta.to_h,
              grammar: { rules: @result.rules, symbols: @result.symbols, attributes: attributes, edited: names(@edited) },
              language: language,
              summary: summary(states), states: states, scope: check_scope(states),
            }
          end

          private

          # @rbs (Array[String] values) -> Array[String]
          def names(values)
            values.map { |value| @names.fetch(value) }.uniq.sort
          end

          # An added or removed midrule action also changes the key of the rule that contains it.
          # @rbs (Table table, Symbol side) -> Array[String]
          def lhs(table, side)
            @result.rules.fetch(side).map { |key| table.rules.fetch(key).lhs }.reject { |name| name.match?(/\A\$?@\{/) }
          end

          # @rbs (Array[change] states) -> change
          def summary(states)
            counts = states.group_by { |s| s[:status] }.transform_values(&:size)
            counts[:unchanged] = @old.reported.size - states.count { |s| s[:old] }
            {
              old_states: @old.reported.size, new_states: @new.reported.size, by_status: counts,
              old_conflicts: Comparator.conflict_counts(@old.reported.values),
              new_conflicts: Comparator.conflict_counts(@new.reported.values),
            }
          end

          # @rbs (Array[change] states) -> change
          def check_scope(states)
            outside = states.reject { |s| s[:in_scope] }
            count = outside.count { |s| s[:table] == :changed }
            extra = names(@edited - @scope)
            size = @new.reported.values.count { |node| !(items(node) & @scope).empty? }
            { declared: @declared, edited_outside: extra, total: size, inside: states.size - outside.size,
              outside: count, annotation_only: outside.size - count, ok: count.zero? && extra.empty? }
          end

          # @rbs (Node node) -> Array[String]
          def kernel(node)
            node.kernel.map { |item| item[@prefix, 1] }.compact.uniq
          end

          # Each nonterminal with an item in the closure has a goto from this state.
          # @rbs (Node? node) -> Array[String]
          def items(node)
            return [] unless node

            kernel(node) | node.transitions.select { |t| t.kind == :goto }.map(&:symbol)
          end

          # @rbs (StateDiff state) -> change?
          def state_change(state)
            a = @old.reported[state.old_id] if state.old_id
            b = @new.reported[state.new_id] if state.new_id
            node = b || a
            return unless node

            if a && b
              status = :changed
              changes = state.changes.dup
              delta = lookahead_changes(a.id, b.id)
              changes[:lookaheads] = delta unless delta.empty?
              same = state.table_row != :changed
              return if same && changes.empty?
            else
              same = false
              kind = a ? :removed : :added
              status = [:merged, :split].include?(state.status) ? state.status : kind
              changes = { transitions: node.transitions.map { |edge| Comparator.transition(edge, kind, edge.table_target) } }
            end
            owners = items(a) | items(b)
            entry = {
              old: a&.id, new: b&.id, old_report: a&.report_id, new_report: b&.report_id,
              class: category(owners, changes), in_scope: !(owners & @scope).empty?, changes: changes,
              kernel: node.kernel, owners: names(kernel(node)), status: status, table: same ? :same : :changed,
            } #: change
            explain(entry, changes[:lookaheads]) if changes[:lookaheads]
            entry
          end

          # @rbs (Array[String] owners, change changes) -> Symbol
          def category(owners, changes)
            return :direct unless (owners & @edited).empty?
            return :context if changes[:kernel] || changes[:transitions]
            (changes[:lookaheads] || changes[:reductions]) ? :lookahead : :resolution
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
              side, table, sets, token = if delta[:added].empty?
                [:old, @old, @before, delta[:removed].first]
              else
                [:new, @new, @after, delta[:added].first]
              end
              path = sets.explain(entry[side], delta[:rule], token)
              next unless path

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
