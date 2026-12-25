//! purpose: Each notation of patterns accepts the texts which its definition says
//! requirements: LEX-01 PREC-02
//! verdict: accept
//! golden: "0x1f" => HEX | ok
//! golden: "10.5" => NUM | ok
//! golden: "10." => NUM $undefined | error@2
//! golden: "ab_9->" => NAME ARROW | ok
//! golden: "\"a\\\"b\"" => STR | ok
//! golden: "$ab@c" => REF ANY | ok
%token-pattern NUM /[0-9]+(\.[0-9]+)?/
%token-pattern HEX /0x[0-9a-f]+/
%token-pattern NAME /[a-z_]\w*/
%token-pattern STR /"([^"\\\n]|\\.)*"/
%token-pattern ARROW /->|=>/
%token-pattern ANY /@./
%token-pattern REF /\${NAME}/
%lex-prec NUM -~ HEX
%%
s: item | s item;
item: NUM | HEX | NAME | STR | ARROW | ANY | REF;
