//! purpose: Different lengths of different tokens are not decided silently by the longest match
//! requirements: PREC-10 RES-04
//! verdict: reject
%token-pattern A /a/
%token-pattern B /ab/
%token-pattern C /b/
%%
s: A C | B;
