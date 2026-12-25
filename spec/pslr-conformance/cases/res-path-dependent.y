//! purpose: Conflicts are looked at for each path to a scanner state
//! requirements: RES-01 RES-05
//! verdict: reject
//! note: "wac" is resolved and "wbc" is not. "zac" is not resolved and "zbc" is
%token-pattern WA /wa/
%token-pattern WB /wb/
%token-pattern W /w(a|b)c/
%token-pattern ZA /za/
%token-pattern ZB /zb/
%token-pattern Z /z(a|b)c/
%lex-prec WA -~ W
%lex-prec ZB -~ Z
%%
s: WA | WB | W | ZA | ZB | Z;
