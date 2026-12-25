//! purpose: An input beyond an unresolved conflict which no token matches is not reported as a new conflict
//! requirements: RES-05
//! verdict: reject
//! note: A and B are unresolved for "a". No token matches "ab", so that "a" is the only report
%token-pattern A /a/
%token-pattern B /a/
%token-pattern C /abc/
%lex-prec A -~ C
%lex-prec B -~ C
%%
s: A | B | C;
