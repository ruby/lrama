%define lr.type ielr
%define lr.keep-unreachable-state
%token a b c d e
%precedence e
%precedence b
%precedence a
%%
s: n3 | n1 | n1 n4;
n0: n5 | c n5 b | n2 a d;
n1: d n2 | a n0 n2;
n2: n0 b a | d c a %prec a | e | %empty;
n3: b n5 b | s a;
n4: n1 n0 n2 n5 | n2 n4 n2;
n5: n4 a n1 %prec d | %empty | n4 a n1 %prec d;
