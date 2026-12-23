/* Three contexts and nine combinations. */
%token p1 p2 p3 c s1 s2 s3
%%
S: p1 A s1 | p1 B s2 | p1 C s3 | p2 B s1 | p2 C s2 | p2 A s3 | p3 C s1 | p3 A s2 | p3 B s3 ;
A: c ;
B: c ;
C: c ;
