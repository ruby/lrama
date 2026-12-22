%define lr.type ielr
%token c b a
%nonassoc c
%nonassoc a
%%
n1: n3 n3;
n3: n4 n1 c | b a;
n4: n3 n3 | b a c;
