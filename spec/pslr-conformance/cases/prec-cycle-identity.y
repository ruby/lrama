//! purpose: A cycle in the precedence for the same text is unresolved (the form of Figure 3.3)
//! requirements: PREC-11
//! verdict: reject
%token-pattern A /a/
%token-pattern B /a/
%token-pattern C /a/
%lex-prec A <- B
%lex-prec B <- C
%lex-prec C <- A
%%
s: A | B | C;
