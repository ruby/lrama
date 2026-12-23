//! purpose: A tie of a token and a set covers only conflicting pairs, too
//! requirements: TIE-03 TIE-01
//! verdict: accept
//! golden: "xm" => X M | ok
//! golden: "ya" => Y Z | error@1
//! note: A and M do not conflict, so that they are not tied. If they were, W would be added and the "m" of "xm" would be a W
%token-pattern X /x/
%token-pattern Y /y/
%token-pattern A /a/
%token-pattern M /m/
%token-pattern Z /a|z/
%token-pattern W /m|w/
%symbol-set group M Z
%lex-tie A group
%lex-tie A W
%lex-prec A <- Z
%lex-prec M <- W
%%
s: X M | Y A | Z | W;
