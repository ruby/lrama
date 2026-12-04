%token A B
%%
program: stmt | prefix ;
prefix: A { extra(); } A ;
stmt: A { x(); } B { y(); } A
    | B { z(); }[m] A { use($m); }
    ;
