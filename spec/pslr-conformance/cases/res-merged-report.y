//! purpose: Unresolved conflicts do not lead to reports of conflicts which happen in no context
//! requirements: RES-07
//! verdict: reject
//! note: Only "ab" in the context of Q is really unresolved. Merging it with the context of P seems to make B and C conflict with D for "abc"
%token-pattern P /p/
%token-pattern Q /q/
%token-pattern X /x/
%token-pattern Y /y/
%token-pattern B /ab/
%token-pattern C /a/
%token-pattern D /abc/
%%
s: P n D | Q n B | Q n C;
n: X | X Y;
