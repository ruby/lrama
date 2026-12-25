//! purpose: Contexts which accept different tokens without a conflict are not split, which keeps the number of states of LALR(1)
//! requirements: LR-05 LR-06
//! verdict: accept
//! lalr-states: 12
//! states: 12
//! canonical-states: 15
%token-pattern P /p/
%token-pattern Q /q/
%token-pattern X /x/
%token-pattern Y /y/
%token-pattern A /a/
%token-pattern B /b/
%%
s: P n A | Q n B;
n: X | X Y | n X;
