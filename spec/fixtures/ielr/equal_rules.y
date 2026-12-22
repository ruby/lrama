%define lr.type ielr
%%
s: 'a' x 'd' | 'b' y 'd' | 'a' y 'e' | 'b' x 'e' ;
x: 'c' 'f' | 'c' 'f' ;
y: 'c' 'f' ;
