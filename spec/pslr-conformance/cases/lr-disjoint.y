//! purpose: Contexts which accept no common token are not split either if nothing conflicts
//! requirements: LR-05 LR-06
//! verdict: accept
//! lalr-states: 14
//! states: 14
//! canonical-states: 15
//! golden: "acf" => A C F | ok
//! golden: "ach" => A C H | error@2
%token-pattern A /a/
%token-pattern B /b/
%token-pattern C /c/
%token-pattern F /f/
%token-pattern G /g/
%token-pattern H /h/
%token-pattern I /i/
%%
s: A x F | A y G | B x H | B y I;
x: C;
y: C;
