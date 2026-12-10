# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  class Grammar
    class Inline
      class Action
        # Keep a whole YYSTYPE copy together when a later expansion replaces its source.
        class GeneratedCode < Lexer::Token::UserCode
          private

          # @rbs () -> bool
          def generated_inline?
            true
          end
        end
      end
    end
  end
end
