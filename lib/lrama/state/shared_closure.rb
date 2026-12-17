# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  class State
    # The closure of a state depends only on the set of nonterminals after the
    # dot of its kernel items, so many states have exactly the same closure.
    # The items of the closure and everything derived only from them, such as
    # the transitions which no kernel item takes part in, are computed once
    # and shared by these states.
    class SharedClosure
      # Items at position 0 in rule id order.
      attr_reader :items #: Array[Item]
      # Items of empty rules.
      attr_reader :empty_items #: Array[Item]
      # Numbers of the symbols which closure items transit by, in ascending order.
      attr_reader :syms #: Array[Integer]
      # Kernel items of the destination of each symbol, when no kernel item of
      # a state transits by the symbol.
      attr_reader :to_items #: Array[Array[Item]]
      # Keys of to_items for the lookup of existing states.
      attr_reader :keys #: Array[Integer]
      # Destination state of each symbol. An entry is nil until a state whose
      # kernel items do not transit by the symbol is found.
      attr_reader :dests #: Array[State?]
      # Symbol number to the index of syms.
      attr_reader :index #: Hash[Integer, Integer]
      # Symbols whose destination is not created yet, in ascending order.
      attr_accessor :unresolved #: Array[Integer]
      # The number of terminal symbols in syms. They are placed first.
      attr_reader :term_count #: Integer

      # @rbs (Array[Item] items, Array[Item] empty_items, Array[Integer] syms, Array[Array[Item]] to_items, Array[Integer] keys, Integer term_count) -> void
      def initialize(items, empty_items, syms, to_items, keys, term_count)
        @items = items
        @empty_items = empty_items
        @syms = syms
        @to_items = to_items
        @keys = keys
        @term_count = term_count
        @dests = Array.new(syms.size)
        @unresolved = syms
        index = {} #: Hash[Integer, Integer]
        i = -1
        syms.each { |sym| index[sym] = (i += 1) }
        @index = index
      end
    end
  end
end
