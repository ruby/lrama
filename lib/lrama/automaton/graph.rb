# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  module Automaton
    Graph = Struct.new(
      :meta,      #: Meta
      :symbols,   #: Array[SymbolInfo]
      :rules,     #: Array[String]
      :rule_info, #: Array[RuleInfo]?
      :states,    #: Array[Node]
      keyword_init: true
    )

    class Graph
      # @rbs () -> Hash[Integer, Node]
      def states_by_id
        states.map { |state| [state.id, state] }.to_h
      end

      # @rbs () -> Hash[Integer, String]
      def state_labels
        states.map do |node|
          number = rule_info ? node.report_id : node.id
          [node.id, number ? number.to_s : "omitted (graph #{node.id})"]
        end.to_h
      end

      # @rbs () -> Graph
      def sort!
        symbols.sort_by!(&:name)
        rules.sort!
        rule_info&.sort_by!(&:id)
        states.sort_by!(&:id).each(&:sort!)
        self
      end
    end

    Meta = Struct.new(
      :lrama_version, #: String
      :grammar_file,  #: String
      :lr_type,       #: Symbol
      :defines,       #: Hash[String, String?]
      keyword_init: true
    )

    SymbolInfo = Struct.new(
      :name,         #: String
      :kind,         #: Symbol
      :display_name, #: String
      :parameterized, #: String?
      :tag,          #: String?
      :precedence,   #: String?
      :printer,      #: String?
      :destructor,   #: String?
      keyword_init: true
    )

    RuleInfo = Struct.new(
      :id,     #: Integer
      :key,    #: String
      :lhs,    #: String
      :rhs,    #: Array[String]
      :action, #: String?
      :prec,   #: String?
      keyword_init: true
    )

    Node = Struct.new(
      :id,                #: Integer
      :report_id,         #: Integer?
      :accessing_symbol,  #: String
      :kernel,            #: Array[String]
      :transitions,       #: Array[Transition]
      :reductions,        #: Array[Reduction]
      :default_reduction, #: String?
      :conflicts,         #: Array[Conflict]
      :resolutions,       #: Array[Resolution]
      :split_from,        #: Integer?
      keyword_init: true
    )

    class Node
      # @rbs () -> Array[Hash[Symbol, untyped]]
      def conflict_entries
        conflicts.flat_map do |conflict|
          conflict.symbols.map { |symbol| { type: conflict.type, symbol: symbol, rules: conflict.rules } }
        end.uniq.sort_by { |entry| [entry[:type], entry[:symbol], entry[:rules]] }
      end

      # @rbs () -> void
      def sort!
        kernel.sort!
        transitions.sort_by!(&:symbol)
        reductions.sort_by!(&:rule).each do |reduction|
          reduction.lookahead&.sort!
          reduction.selected&.sort!
        end
        conflicts.each { |conflict| conflict.symbols.sort! }
        conflicts.sort_by! { |conflict| [conflict.type, conflict.symbols, conflict.rules] }
        resolutions.sort_by! { |resolution| [resolution.symbol, resolution.rule] }
      end
    end

    Transition = Struct.new(
      :symbol,   #: String
      :kind,     #: Symbol
      :to,       #: Integer
      :target,   #: Integer?
      :selected, #: bool
      keyword_init: true
    )

    class Transition
      # @rbs () -> Integer
      def table_target
        target || to
      end
    end

    Reduction = Struct.new(
      :rule,      #: String
      :lookahead, #: Array[String]?
      :selected,  #: Array[String]?
      keyword_init: true
    )

    Conflict = Struct.new(
      :type,    #: Symbol
      :symbols, #: Array[String]
      :rules,   #: Array[String]
      keyword_init: true
    )

    Resolution = Struct.new(
      :symbol,        #: String
      :rule,          #: String
      :which,         #: Symbol
      :by_precedence, #: bool
      keyword_init: true
    )
  end
end
