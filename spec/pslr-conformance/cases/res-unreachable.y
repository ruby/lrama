//! purpose: A conflict in a state which became unreachable because precedence removed a shift is not reported
//! requirements: RES-04
//! verdict: accept
//! golden: "xt" => X T | ok
//! golden: "xta" => X T A | error@2
%token-pattern X /x/
%token-pattern T /t/
%token-pattern A /a/
%token-pattern B /a/
%left T
%%
s: short T | X T suffix;
short: X %prec T;
suffix: A | B;
