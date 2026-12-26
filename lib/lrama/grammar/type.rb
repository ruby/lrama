# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  class Grammar
    class Type
      # TODO: rbs-inline 0.11.0 doesn't support instance variables.
      #       Move these type declarations above instance variable definitions, once it's supported.
      #       see: https://github.com/soutaro/rbs-inline/pull/149
      #
      # @rbs!
      #   @id: Grammar::Symbol::Id
      #   @tag: Lexer::Token::Tag?
      #   @location: Lexer::Location?

      attr_reader :id #: Grammar::Symbol::Id
      attr_reader :tag #: Lexer::Token::Tag?
      attr_reader :location #: Lexer::Location?

      # @rbs (id: Grammar::Symbol::Id, tag: Lexer::Token::Tag?, ?location: Lexer::Location?) -> void
      def initialize(id:, tag:, location: nil)
        @id = id
        @tag = tag
        @location = location
      end

      # @rbs (Grammar::Type other) -> bool
      def ==(other)
        self.class == other.class &&
        self.id == other.id &&
        self.tag == other.tag
      end
    end
  end
end
