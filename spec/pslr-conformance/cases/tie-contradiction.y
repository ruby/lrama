//! purpose: `%lex-no-tie` for a pair which is tied through other tokens is refused
//! requirements: TIE-06
//! verdict: reject
%token-pattern A /a/
%token-pattern B /[ab]/
%token-pattern C /c/
%lex-prec B <~ A
%lex-tie A C
%lex-tie C B
%lex-no-tie A B
%%
s: A | B | C;
