%token A B
%%
program: stmt ;
stmt: A { x(); } B { y(); } A
    | B { z(); }[m] A { use($m); }
    ;
