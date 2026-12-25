//! purpose: If a token of the parser state matches, it is selected even if another token has a longer match
//! requirements: ERR-01 SCAN-01
//! verdict: accept
//! golden: "p>>" => P GT GT | ok
//! golden: "q>>" => Q SHR | ok
//! golden: "p>q" => P GT Q | error@2
%token-pattern P /p/
%token-pattern Q /q/
%token-pattern GT />/
%token-pattern SHR />>/
%%
s: P GT GT | Q SHR;
