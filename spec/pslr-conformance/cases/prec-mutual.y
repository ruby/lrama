//! purpose: Neither of two tokens which are declared to win against each other is selected
//! requirements: PREC-11
//! verdict: reject
%token-pattern A /a/
%token-pattern B /a/
%lex-prec A <- B
%lex-prec B <- A
%%
s: A | B;
