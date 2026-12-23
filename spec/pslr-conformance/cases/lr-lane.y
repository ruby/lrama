//! purpose: States are split early enough if a reduce/reduce conflict shows up only after several shifts
//! requirements: LR-01
//! verdict: accept
//! golden: "ackkd" => A C K K D | ok
//! golden: "bckkd" => B C K K D | ok
//! golden: "ackke" => A C K K E | ok
//! golden: "bckke" => B C K K E | ok
//! note: Splitting only the state with the conflict does not help while the states after C and K on the way to it stay merged
%token-pattern A /a/
%token-pattern B /b/
%token-pattern C /c/
%token-pattern D /d/
%token-pattern E /e/
%token-pattern K /k/
%%
s: A x D | B y D | A y E | B x E;
x: C K K;
y: C K K;
