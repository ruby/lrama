//! purpose: A <- C does not follow from A <- B and B <- C
//! requirements: PREC-09 PREC-11
//! verdict: reject
%token-pattern A /a/
%token-pattern B /a/
%token-pattern C /a/
%lex-prec A <- B
%lex-prec B <- C
%%
s: A | B | C;
