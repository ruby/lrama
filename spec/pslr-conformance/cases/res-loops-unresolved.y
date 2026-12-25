//! purpose: An unresolved conflict which repetition in a pattern brings up again and again is reported once for each parser state and profile
//! requirements: RES-05
//! verdict: reject
%token-pattern A /a+/
%token-pattern B /(aa)+/
%lex-prec A -~ B
%%
s: A | B;
