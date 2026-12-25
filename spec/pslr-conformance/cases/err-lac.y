//! purpose: A token which only the merged state accepts is reported as an error without a reduction before it
//! requirements: ERR-05 ERR-06 ERR-07 LR-05
//! verdict: accept
//! golden: "pxb" => P X B | error@2
//! golden: "pxya" => P X Y A | ok
//! golden: "qxb" => Q X B | ok
//! note: The reduction of n: X (a rule action) must not happen before the error in "pxb"
%token-pattern P /p/
%token-pattern Q /q/
%token-pattern X /x/
%token-pattern Y /y/
%token-pattern A /a/
%token-pattern B /b/
%%
s: P n A | Q n B;
n: X | X Y;
