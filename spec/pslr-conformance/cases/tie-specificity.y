//! purpose: The more specific declaration is preferred, in the order yyall, two sets, a token and a set, two tokens
//! requirements: TIE-05 TIE-02
//! verdict: accept
//! golden: "pa" => P A2 | error@1
//! golden: "qb" => Q B2 | error@1
//! golden: "rc" => R C2 | error@1
//! golden: "td" => T D1 | ok
//! golden: "we" => W E2 | error@1
//! note: If a pair is tied, the token with 2 is selected and is an error. Otherwise the one with 1 is selected
%token-pattern P /p/
%token-pattern Q /q/
%token-pattern R /r/
%token-pattern T /t/
%token-pattern W /w/
%token-pattern A1 /a/
%token-pattern A2 /a/
%token-pattern B1 /b/
%token-pattern B2 /b/
%token-pattern C1 /c/
%token-pattern C2 /c/
%token-pattern D1 /d/
%token-pattern D2 /d/
%token-pattern E1 /e/
%token-pattern E2 /e/
%symbol-set a_left A1
%symbol-set a_right A2
%symbol-set b_left B1
%symbol-set b_right B2
%symbol-set c_right C2
%symbol-set d_left D1
%symbol-set d_right D2
%lex-tie a_left a_right
%lex-tie B1 b_right
%lex-no-tie b_left b_right
%lex-tie C1 C2
%lex-no-tie C1 c_right
%lex-no-tie D1 D2
%lex-tie d_left d_right
%lex-tie yyall E1
%lex-no-tie yyall yyall
%lex-prec A1 <- A2
%lex-prec B1 <- B2
%lex-prec C1 <- C2
%lex-prec D1 <- D2
%lex-prec E1 <- E2
%%
s: P A1 | Q B1 | R C1 | T D1 | W E1 | A2 | B2 | C2 | D2 | E2;
