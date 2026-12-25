//! purpose: White space and two kinds of comments are skipped, and their text is given to the action of the next token
//! requirements: LAY-01 LAY-02 LAY-03 LAY-04 LAY-05 ACT-01
//! verdict: accept
//! golden: "a / b" => ID DIV ID | ok
//! golden: "a//x\n/b" => ID DIV ID | ok
//! golden: "/*/*/a /**/ /b*/" => ID DIV ID $undefined | error@14
//! golden: " " => $end | error@1
%token-pattern ID /[a-z]+/
%token-pattern DIV /\//
%token-pattern YYLAYOUT_SPACE /[ \n]+/
%token-pattern YYLAYOUT_LINE /\/\/.*/
%token-pattern YYLAYOUT_BLOCK /\/\*(.|\n)*\*\//
%lex-prec DIV -~ YYLAYOUT_LINE
%lex-prec DIV -~ YYLAYOUT_BLOCK
%lex-prec YYLAYOUT_BLOCK -s YYLAYOUT_BLOCK
%%
e: e DIV ID | ID;
