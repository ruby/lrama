//! purpose: `%lex-no-tie` means the same with swapped sides and is not transitive
//! requirements: TIE-05
//! verdict: accept
//! golden: "pa" => P A1 | ok
//! golden: "ra" => R A3 | ok
//! note: A1 and A2 are not reported, and neither are A2 and A3. No declaration names A1 and A3, so that they are reported as candidates
%token-pattern P /p/
%token-pattern Q /q/
%token-pattern R /r/
%token-pattern A1 /a/
%token-pattern A2 /[ab]/
%token-pattern A3 /[a-c]/
%lex-no-tie A2 A1
%lex-no-tie A2 A3
%%
s: P A1 | Q A2 | R A3;
