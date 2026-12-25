//! purpose: A shorter match stays selected only if it wins against all tokens at the end
//! requirements: RES-02
//! verdict: reject
//! note: A wins against B, but no declaration relates its length to that of C
%token-pattern A /a/
%token-pattern B /ab/
%token-pattern C /ab/
%lex-prec B -< A
%lex-prec B <- C
%%
s: A | B | C;
