//! purpose: NUL, newline and bytes from 0x80 are distinct characters
//! requirements: LEX-04 LEX-01
//! verdict: accept
//! golden: "a\u0000b" => WORD OTHER WORD | ok
//! golden: "#x\ny" => REST NL WORD | ok
%token-pattern WORD /[a-z]+/
%token-pattern REST /#.*/
%token-pattern NL /\n/
%token-pattern OTHER /[^ -~\n]+/
%%
s: item | s item;
item: WORD | REST | NL | OTHER;
