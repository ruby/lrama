# rbs_inline: enabled
# frozen_string_literal: true

require_relative "simulator/result"

module Lrama
  module ErrorReporting
    class Simulator
      # @rbs!
      #   type frame = [Integer, frame?]

      EMPTY = -2

      attr_reader :lhs_by_rule, :rhs_lengths #: Array[Integer]
      attr_reader :final #: Integer

      # @rbs (Context context) -> void
      def initialize(context)
        @context = context
        @pact = context.yypact
        @pgoto = context.yypgoto
        @lhs_by_rule = context.yyr1
        @rhs_lengths = context.yyr2
        @term_count = context.yyntokens
        @final = context.yyfinal
        @error_token = context.states.find_symbol_by_s_value!("YYerror").number
      end

      # Tokens use internal symbol numbers. Like yyparse, stop at the first EOF.
      # @rbs (Array[Integer] tokens) ?{ () -> void } -> Result
      def parse(tokens)
        position = 0
        lookahead = EMPTY
        stack = [0, nil] #: frame
        mark = stack
        visits = [] #: Array[Integer]
        loop do
          yield if block_given?
          state = stack[0]
          if lookahead == EMPTY && reads_lookahead?(state)
            lookahead = tokens.fetch(position, 0)
            if lookahead == @error_token
              raise ArgumentError, "token #{position + 1}: YYerror signals a scanner error; interpret does not simulate error recovery"
            end
          end
          transition = action(state, lookahead)
          if transition > 0
            stack = mark = [transition, stack]
            return Result.new(true, states(mark), lookahead, position) if transition == @final
            if position < tokens.size
              visits.clear
              position += 1
            else
              # Implicit EOF pushes a frame without consuming input.
              check_progress!(visits, 0, position)
            end
            lookahead = EMPTY
          elsif transition < 0
            rule = -transition
            length = @rhs_lengths.fetch(rule)
            check_progress!(visits, length, position)
            length.times { stack = stack[1] or raise "invalid LR reduction" }
            stack = [goto(stack[0], @lhs_by_rule.fetch(rule)), stack]
          else
            return Result.new(false, states(mark), lookahead, position)
          end
        end
      end

      # @rbs (Integer state) -> bool
      def reads_lookahead?(state)
        @pact.fetch(state) != @context.yypact_ninf
      end

      # @rbs (Integer state, Integer token) -> Integer
      def action(state, token)
        base = @pact.fetch(state)
        unless base == @context.yypact_ninf
          index = base + token
          if table_entry?(index, token)
            entry = @context.yytable.fetch(index)
            return entry == @context.yytable_ninf ? 0 : entry
          end
        end
        -@context.yydefact.fetch(state)
      end

      # @rbs (Integer state, Integer lhs) -> Integer
      def goto(state, lhs)
        nonterminal = lhs - @term_count
        index = @pgoto.fetch(nonterminal) + state
        table_entry?(index, state) ? @context.yytable.fetch(index) : @context.yydefgoto.fetch(nonterminal)
      end

      private

      # @rbs (Integer index, Integer key) -> bool
      def table_entry?(index, key)
        index >= 0 && index <= @context.yylast && @context.yycheck[index] == key
      end

      # With fixed input, revisiting a state above the same stack prefix repeats the same transition.
      # @rbs (Array[Integer] visits, Integer length, Integer position) -> void
      def check_progress!(visits, length, position)
        visits << 0 if visits.empty?
        visits[-1] = visits.fetch(-1) + 1
        if visits.fetch(-1) > @context.yynstates || visits.size > @context.yynstates
          raise ArgumentError, "LR table made no progress at token #{position + 1}"
        end
        visits << 0 if length.zero?
        visits.pop(length - 1) if length > 1
      end

      # Shared tails preserve the last shift without copying the stack on each token.
      # @rbs (frame? frame) -> Array[Integer]
      def states(frame)
        result = [] #: Array[Integer]
        while frame
          result << frame[0]
          frame = frame[1]
        end
        result.reverse!
      end
    end
  end
end
