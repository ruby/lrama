//! purpose: A state whose only action is one reduction reads no token, and the state after the reduction scans it
//! requirements: SCAN-05 ACC-02 LR-02 ERR-05
//! verdict: accept
//! golden: "n<" => N LT $end | error@2
//! golden: "n<n" => N LT N $end | error@3
//! golden: "n<n<" => N LT N TAG | ok
//! note: The second "<" is read in a state where `%nonassoc` makes LT an error, so that it is a TAG
%token-pattern N /n/
%token-pattern LT /</
%token-pattern TAG /</
%lex-prec TAG <- LT
%nonassoc LT
%%
s: e TAG;
e: e LT e | N;
