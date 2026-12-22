%define lr.type ielr
%token t0 t1 t2
%nonassoc t0 t2 t1
%%
start: n0 ;
n0: t1 | t0 | n3 t0 %prec t2 ;
n1: t0 | t1 t1 n2 n0 n3 %prec t0 | n4 ;
n2: t2 | n0 n3 t1 n1 | t0 t1 | t1 n1 n2 %prec t0 | n0 ;
n3: %empty | t0 n1 n0 t2 n1 | n4 n4 n4 n2 ;
n4: t0 t1 | n0 t2 t0 %prec t0 ;
