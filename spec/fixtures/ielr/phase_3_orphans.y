%define lr.type ielr
%token t0 t1 t2 t3
%nonassoc t1 t2
%%
start: n0 ;
n0: %empty | t1 n3 | n5 t2 | t0 n1 t3 n4 t2 ;
n1: t1 t0 | n3 ;
n2: %empty | t2 n4 | n2 t1 %prec t0 | t3 %prec t2 | t0 n2 %prec t2 ;
n3: t1 t3 | t2 n5 | %prec t1 ;
n4: t1 | %empty | n2 t0 t3 t2 %prec t2 | n3 t0 n2 t0 %prec t2 | n2 %prec t0 ;
n5: t3 t3 | %empty | t1 | t0 t2 n1 n1 | n4 n1 n3 n1 ;
