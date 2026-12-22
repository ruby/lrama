%define lr.type ielr
%token t0 t1 b id
%nonassoc t0
%right t1
%%
start: x | t1 x t0 ;
x: b b n | b b n ;
n: id %prec t1 | id t0 ;
