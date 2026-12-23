//! purpose: A `<~` between a token and itself, like `A <~ A`, is refused
//! requirements: PREC-13
//! verdict: reject
%token-pattern A /a+/
%token-pattern B /b/
%lex-prec A <~ A
%%
s: A B;
