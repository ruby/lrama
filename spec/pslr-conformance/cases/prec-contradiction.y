//! purpose: Contradicting declarations about the lengths of one pair are unresolved and not decided silently, for example by the last one
//! requirements: PREC-11
//! verdict: reject
%token-pattern A /a/
%token-pattern B /ab/
%lex-prec A -~ B
%lex-prec A -s B
%%
s: A | B;
