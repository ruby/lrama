//! purpose: A token which `%nonassoc` turns into an error is accepted neither by a reduction nor by a shift
//! requirements: LR-02 LR-08 ERR-05 ERR-06 ACC-02
//! verdict: accept
//! golden: "n=n" => N EQ N | ok
//! golden: "n=n=n" => N EQ N EQ | error@3
//! golden: "n+n=n+n" => N PLUS N EQ N PLUS N | ok
%token-pattern N /n/
%token-pattern EQ /=/
%token-pattern PLUS /\+/
%nonassoc EQ
%left PLUS
%%
s: e;
e: e EQ e | e PLUS e | N;
