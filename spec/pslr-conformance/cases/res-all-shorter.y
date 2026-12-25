//! purpose: A longer match must win against all shorter matches, not only against the best one so far
//! requirements: RES-01
//! verdict: reject
//! note: For "abc", C wins against B, which is the best so far, but no declaration relates it to A
%token-pattern A /a/
%token-pattern B /ab/
%token-pattern C /abc/
%lex-prec A -~ B
%lex-prec B -~ C
%%
s: A | B | C;
