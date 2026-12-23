//! purpose: The template argument list of section 4.4. It has 18 states with LALR(1), 19 with PSLR(1) and 22 with canonical LR(1)
//! requirements: LR-03 LR-06 LR-08 SCAN-01 LAY-02
//! verdict: accept
//! lalr-states: 18
//! states: 19
//! canonical-states: 22
//! golden: "a<b<c>> d;" => ID LT ID LT ID RANGLE RANGLE ID SEMI | ok
//! golden: "a>>b;" => ID RSHIFT ID SEMI | ok
%token-pattern ID /[a-zA-Z][a-zA-Z0-9_]*/
%token-pattern LT /</
%token-pattern RANGLE />/
%token-pattern RSHIFT />>/
%token-pattern SEMI /;/
%token-pattern YYLAYOUT /[ \t\r\n]+/
%lex-no-tie RANGLE RSHIFT
%%
start: decl SEMI | expr SEMI;
decl: type id;
type: id LT type RANGLE | ID;
expr: id RSHIFT id;
id: ID;
