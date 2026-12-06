# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  class Lexer
    module Token
      class UserCode < Base
        attr_accessor :tag #: Lexer::Token::Tag?

        # @rbs () -> Array[Lrama::Grammar::Reference]
        def references
          @references ||= GrammarScanner.new(GrammarFile.new("(user code)", s_value)).references
        end
      end
    end
  end
end
