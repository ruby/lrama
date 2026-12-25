//! purpose: If only one context is unresolved, the states are not merged, which would add unrelated tokens to the conflict
//! requirements: RES-07 LR-03
//! verdict: reject
//! note: Only "ab" in the context of Q is really unresolved, and only B matches at its end. E of the context of P must not be reported with it
%token-pattern P /p/
%token-pattern Q /q/
%token-pattern X /x/
%token-pattern Y /y/
%token-pattern B /ab/
%token-pattern C /a/
%token-pattern E /ab/
%%
s: P n E | Q n B | Q n C;
n: X | X Y;
