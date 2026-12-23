//! purpose: A shortest match which contradicts the default longest match is unresolved (the form of Figure 3.5)
//! requirements: PREC-11 RES-01
//! verdict: reject
%token-pattern A /a|abc/
%token-pattern B /ab/
%lex-prec A -s B
%%
s: A | B;
