//! purpose: Matches of the same text are not decided silently by declaration order
//! requirements: PREC-10 RES-04
//! verdict: reject
%token-pattern A /a/
%token-pattern B /a/
%token-pattern X /x/
%token-pattern Y /y/
%%
s: A X | B Y;
