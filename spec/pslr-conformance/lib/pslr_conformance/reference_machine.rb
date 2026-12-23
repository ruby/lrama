# frozen_string_literal: true

require_relative "canonical"

module PslrConformance
  # Runs the reference on an input and writes down everything which a parser shows to the
  # outside. The events are arrays:
  #
  #   ["L", token, hex of the text]           a layout token was skipped
  #   ["T", token, hex of the lexeme, hex of the layout before it]
  #   ["R", rule, values]                     a reduction, and so a semantic action, with the
  #                                           values of the named tokens on the right side. The
  #                                           value of a token is the number of tokens before it.
  #   ["E", offset, tokens which were expected]
  #   ["A"]                                   accepted
  #
  # A token which nothing matches is "$undefined" with one byte (section 3.5.1).
  class ReferenceMachine
    class Endless < StandardError; end
    class Conflict < StandardError; end

    UNDEFINED = "$undefined"

    # Points in the input where the result is not fixed by the dissertation. The
    # comparison treats them as open instead of guessing.
    attr_reader :open

    # Called with the state, the rest of the input and the position before each scan
    attr_accessor :on_read

    def initialize(canonical)
      @canonical = canonical
      @spec = canonical.spec
    end

    # `events` can be any object with `<<`.
    def run(input, events = [])
      input = input.b
      @open = {}
      @values = [nil] # parallel to the stack
      @count = 0
      stack = [0]
      position = 0
      token = nil
      steps = 0
      loop do
        raise Endless if (steps += 1) > 20 * (input.bytesize + 2) * (@canonical.states.size + 1)
        if token.nil?
          unless @canonical.reads_token?(stack.last)
            reduce(stack, @canonical.only_reduction(stack.last), events)
            next
          end
          token, position, start = read(stack.last, input, position, events)
          unless shiftable?(stack, token)
            events << ["E", start, expected(stack)]
            return events
          end
        end
        kind, argument = @canonical.action(stack.last, token)
        case kind
        when :shift
          stack << argument
          @values << @count - 1
          token = nil
        when :reduce then reduce(stack, argument, events)
        when :accept
          events << ["A"]
          return events
        else
          events << ["E", start, expected(stack)]
          return events
        end
      end
    end

    # The tokens which can be shifted after the reductions which they allow.
    def expected(stack)
      @spec.terminals.select { |t| shiftable?(stack, t) }.sort
    end

    # The exploratory parse of section 3.5.2, without semantic actions.
    def shiftable?(stack, token)
      return false if token == UNDEFINED
      stack = stack.dup
      limit = 50 * (stack.size + @canonical.states.size)
      loop do
        kind, argument = @canonical.action(stack.last, token)
        return true if %i[shift accept].include?(kind)
        return false if kind == :error
        raise Endless if (limit -= 1).zero?
        reduce(stack, argument, nil)
      end
    end

    private

    def reduce(stack, rule, events)
      size = @spec.rules[rule].rhs.size
      stack.pop(size)
      if events
        events << ["R", rule, @spec.token_values(rule, @values.pop(size))]
        @values << nil
      end
      stack << @canonical.goto(stack.last, rule)
    end

    # => [token, position after it, position of it]
    def read(state, input, position, events)
      layout = "".b
      loop do
        rest = input.byteslice(position..-1)
        @on_read&.call(state, rest, position)
        token, length = select(state, rest, position)
        text = rest.byteslice(0, length)
        if @spec.layout_names.include?(token)
          events << ["L", token, hex(text)]
          layout << text
          position += length
          next
        end
        events << ["T", token, hex(text), hex(layout)]
        @count += 1
        return [token, position + length, position]
      end
    end

    def select(state, rest, position)
      return [Spec::END_TOKEN, 0] if rest.empty?
      scanner = @canonical.scanner
      found = scanner.select(rest, @canonical.scanned(state))
      raise Conflict, "#{rest.inspect} in state #{state}" if found.kind == :conflict
      return [found.token, found.length] if found.kind == :match
      # A merged state may accept more tokens, and the choice of a token which is an
      # error anyway may depend on them (decision D-06).
      @open[position] = scanner.fallback_open?(rest) ? :rules : :merging
      found = scanner.select_fallback(rest)
      found.kind == :match ? [found.token, found.length] : [UNDEFINED, 1]
    end

    def hex(text)
      text.unpack1("H*")
    end
  end
end
