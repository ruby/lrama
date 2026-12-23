//! purpose: Only tokens which the parser state accepts are candidates (regular expression or division)
//! requirements: SCAN-01 SCAN-02 SCAN-03 SCAN-05 LAY-01
//! verdict: accept
//! golden: "a/b/c" => ID DIV ID DIV ID | ok
//! golden: "/b/" => REGEX | ok
//! golden: "a / /b/ / c" => ID DIV REGEX DIV ID | ok
//! golden: "a/" => ID DIV $end | error@2
%token-pattern ID /[a-z]+/
%token-pattern DIV /\//
%token-pattern REGEX /\/[^\/\n]+\//
%token-pattern YYLAYOUT / +/
%%
e: e DIV t | t;
t: ID | REGEX;
