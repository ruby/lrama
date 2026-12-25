//! purpose: Pairs which conflict and of which some state accepts only one are reported
//! requirements: TIE-04
//! verdict: accept
//! golden: "pif" => P IF | ok
//! golden: "qif" => Q ID | ok
%token-pattern P /p/
%token-pattern Q /q/
%token-pattern IF /if/
%token-pattern ID /[a-o]+/
%token-pattern N /0/
%token-pattern M /1/
%%
s: P IF N | P IF | Q ID M | Q ID;
