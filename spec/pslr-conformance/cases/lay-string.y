//! purpose: In a string, its content is preferred to white space, and expressions can be embedded (composition of different languages)
//! requirements: LAY-03 SCAN-01 LAY-01
//! verdict: accept
//! golden: "\"a b\"" => Q TEXT Q | ok
//! golden: "\" #{ a } \"" => Q TEXT OPEN ID CLOSE TEXT Q | ok
//! golden: "\"#{ \"x\" }\"" => Q OPEN Q TEXT Q CLOSE Q | ok
%token-pattern ID /[a-z]+/
%token-pattern Q /"/
%token-pattern TEXT /[^"#]+/
%token-pattern OPEN /#\{/
%token-pattern CLOSE /\}/
%token-pattern YYLAYOUT / +/
%lex-prec YYLAYOUT << TEXT
%%
e: ID | Q parts Q;
parts: %empty | parts part;
part: TEXT | OPEN e CLOSE;
