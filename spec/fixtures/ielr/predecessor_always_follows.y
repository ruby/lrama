%define lr.type ielr
%token b c a d
%nonassoc a
%precedence b
%%
s: b n1 | n0;
n0: n1 | n5;
n1: c n3 a;
n3: n4 d;
n4: n3 %prec b | %empty;
n5: c n4 n5 | a;
