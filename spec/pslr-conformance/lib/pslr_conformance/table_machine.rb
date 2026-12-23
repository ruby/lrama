# frozen_string_literal: true

require_relative "tables"

module PslrConformance
  # The run-time part of Model: a parser which is driven by Tables, with pseudo_scan of
  # Definition 3.2.16, the fallback row and LAC of section 3.5, and layout of section 3.6.
  # Events are described in ReferenceMachine.
  class TableMachine
    UNDEFINED = "$undefined"

    def initialize(spec, tables, fallback, layout, mutation: nil)
      @spec = spec
      @tables = tables
      @fallback = fallback
      @layout = layout
      @mutation = mutation
    end

    def run_all(inputs)
      inputs.map { |input| run(input) }
    end

    def run(input)
      input = input.b
      @events = []
      @kept_layout = "".b
      @values = [nil] # parallel to the stack
      @count = 0
      stack = [0]
      previous = 0
      position = start = 0
      token = nil
      (200 * (input.bytesize + 2) + 100 * @tables.size).times do
        state = stack.last
        if token.nil?
          unless @tables.reads_token?(state) || mutated?(:scans_before_reducing)
            previous = state
            reduce(stack, @tables.defaults[state], @events, @values)
            next
          end
          token, position, start = read(scanned_row(state, previous), input, position)
          return error(stack, start) unless mutated?(:no_lac) || shiftable?(stack, token)
        end
        kind, argument = action(state, token)
        previous = state
        case kind
        when :shift
          stack << argument
          @values << @count - 1
          token = nil
        when :reduce then reduce(stack, argument, @events, @values)
        when :accept then return @events << ["A"]
        else return error(stack, start)
        end
      end
      @events << ["endless"]
    end

    private

    def mutated?(name)
      @mutation == name
    end

    def scanned_row(state, previous)
      return 0 if mutated?(:row_of_start_state)
      mutated?(:stale_state) ? previous : state
    end

    def action(state, token)
      @tables.reads_token?(state) ? @tables.action(state, token) : [:reduce, @tables.defaults[state]]
    end

    def error(stack, position)
      expected = @spec.terminals.select do |t|
        mutated?(:expected_from_row) ? @tables.action(stack.last, t)[0] != :error : shiftable?(stack, t, quiet: true)
      end
      @events << ["E", position, expected.sort]
    end

    def reduce(stack, rule, events, values = nil)
      size = @spec.rules[rule].rhs.size
      stack.pop(size)
      if values
        popped = values.pop(size)
        popped = popped.map { @count - 1 } if mutated?(:token_value_overwritten)
        values << nil
      end
      events << ["R", rule, values ? @spec.token_values(rule, popped) : []] if events
      stack << @tables.goto(stack.last, rule)
    end

    def shiftable?(stack, token, quiet: false)
      return false if token == UNDEFINED
      stack = stack.dup
      events = mutated?(:actions_in_exploration) && !quiet ? @events : nil
      1000.times do
        kind, argument = action(stack.last, token)
        return true if %i[shift accept].include?(kind)
        return false if kind == :error
        reduce(stack, argument, events)
      end
      false
    end

    def read(state, input, position)
      layout = mutated?(:layout_not_cleared) ? @kept_layout : "".b
      loop do
        rest = input.byteslice(position..-1)
        token, length = select(state, rest)
        text = rest.byteslice(0, length)
        if @layout.include?(token) && !mutated?(:layout_returned)
          @events << ["L", token, hex(text)]
          layout = "".b if mutated?(:layout_keeps_last)
          layout << text
          position += length
          next
        end
        layout = "".b if token == Spec::END_TOKEN && mutated?(:layout_lost_at_end)
        @events << ["T", token, hex(text), hex(layout)]
        @events << @events.last if mutated?(:token_action_twice)
        @count += 1
        return [token, position + length, position]
      end
    end

    def select(state, rest)
      return [mutated?(:end_is_undefined) ? UNDEFINED : Spec::END_TOKEN, 0] if rest.empty?
      found = scan(state, rest) unless mutated?(:fallback_first)
      found ||= scan_fallback(rest) unless mutated?(:no_fallback)
      found || [UNDEFINED, mutated?(:undefined_takes_rest) ? rest.bytesize : 1]
    end

    def scan(state, rest)
      return @tables.scan(state, rest) unless %i[stops_at_first_match consumes_walk always_replaces].include?(@mutation)
      scanner = [0, nil]
      length = walked = 0
      rest.each_byte.with_index do |byte, i|
        before = scanner
        scanner, updated = @tables.scan_step(state, scanner, byte)
        break if scanner[0] == Tables::DEAD
        walked = i + 1
        if mutated?(:always_replaces) && (token = @tables.rows[state][scanner[0]])
          scanner = [scanner[0], token]
          updated = true
        end
        length = walked if updated
        break if mutated?(:stops_at_first_match) && before[1].nil? && scanner[1]
      end
      scanner[1] && [scanner[1], mutated?(:consumes_walk) ? walked : length]
    end

    # All matches with all tokens. The rules of the user decide first, and the traditional
    # rules decide for pairs without one (section 3.5.1).
    def scan_fallback(rest)
      state = 0
      matches = []
      rest.each_byte.with_index do |byte, i|
        state = @fallback[:next][state][byte] or break
        @fallback[:accepts][state].each { |t| matches << [i + 1, t] }
      end
      return if matches.empty?
      winners = matches.select { |m| matches.all? { |o| m == o || beats?(m, o) } }
      return winners[0].reverse if winners.size == 1
      length = matches.map(&:first).max
      [@fallback[:names].find { |t| matches.include?([length, t]) }, length]
    end

    def beats?((length, token), (other_length, other))
      rules = mutated?(:fallback_ignores_rules) ? { identity: {}, length: {} } : @fallback
      if length == other_length
        wins, loses = [[other, token], [token, other]].map { |pair| rules[:identity].key?(pair) }
        return wins if wins != loses
        order = @fallback[:names].index(token) <=> @fallback[:names].index(other)
        return mutated?(:fallback_last_declared) ? order > 0 : order < 0
      end
      return rules[:length].fetch([other, token], :new) == :new if length > other_length
      rules[:length][[token, other]] == :old
    end

    def hex(text)
      text.unpack1("H*")
    end
  end
end
