# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  class State
    # PSLR Inadequacy detection
    # Based on Section 3.4.3 from the PSLR dissertation
    #
    # PSLR inadequacy occurs when state merging causes different
    # pseudo-scanner behavior
    class PslrInadequacy
      # Inadequacy types
      LR_RELATIVE = :lr_relative      #: Symbol
      PSLR_RELATIVE = :pslr_relative  #: Symbol

      attr_reader :type #: Symbol
      attr_reader :state #: State
      attr_reader :conflicting_states #: Array[State]
      attr_reader :details #: Hash[Symbol, untyped]

      # @rbs (type: Symbol, state: State, conflicting_states: Array[State], details: Hash[Symbol, untyped]) -> void
      def initialize(type:, state:, conflicting_states:, details:)
        @type = type
        @state = state
        @conflicting_states = conflicting_states
        @details = details
      end

      # @rbs () -> String
      def to_s
        message = "PSLR Inadequacy (#{type}): state #{state.id} conflicts with states #{conflicting_states.map(&:id).join(', ')}"
        return message if details[:profiles].nil?

        profiles = details[:profiles].map do |profile, state_ids|
          "#{state_ids.join(', ')} => #{profile.inspect}"
        end

        "#{message} (profiles: #{profiles.join(' | ')})"
      end
    end
  end
end
