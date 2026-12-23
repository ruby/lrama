//! purpose: A conflict which shows up in several scanner states is reported once for each parser state
//! requirements: RES-05 RES-04
//! verdict: reject
//! note: "a" and "b" lead to states which differ only in whether C can follow, and A and B are unresolved in both
%token-pattern A /a|b/
%token-pattern B /a|b/
%token-pattern C /ax/
%lex-prec A -~ C
%lex-prec B -~ C
%%
s: A | B | C;
