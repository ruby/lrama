//! purpose: A cycle of declarations about lengths and about tokens is unresolved (the form of Figure 3.4)
//! requirements: PREC-11 RES-01
//! verdict: reject
%token-pattern A /a/
%token-pattern B /ab/
%token-pattern C /abc/
%lex-prec A -~ B
%lex-prec B -~ C
%lex-prec C -< A
%%
s: A | B | C;
