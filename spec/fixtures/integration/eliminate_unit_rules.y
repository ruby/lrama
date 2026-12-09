%{

#include <stdio.h>
#include "eliminate_unit_rules.h"
#include "eliminate_unit_rules-lexer.h"

static void print_location(YYLTYPE *loc);
static int yyerror(YYLTYPE *loc, const char *str);

%}

%union {
    int val;
}

%token <val> NUM
%type <val> program expr term factor

%locations

/* The destructors tell the kinds of the symbols discarded on errors, which
   are taken from the states on the stack.  */
%destructor { printf("discard expr %d ", $$); } expr
%destructor { printf("discard term %d ", $$); } term
%destructor { printf("discard factor %d ", $$); } factor

%%

/* expr: term and term: factor are reduced in states with a shift, and
   factor: NUM in a state without other actions.  */
program : expr { printf("=> %d ", $1); print_location(&@1); }
        ;
expr : term
     | expr '+' term { printf("term "); print_location(&@3); printf(" "); $$ = $1 + $3; }
     ;
term : factor
     | term '*' factor { printf("factor "); print_location(&@3); printf(" "); $$ = $1 * $3; }
     ;
factor : NUM
       | '(' expr ')' { $$ = $2; }
       ;

%%

static void print_location(YYLTYPE *loc) {
    printf("%d.%d-%d.%d", loc->first_line, loc->first_column, loc->last_line, loc->last_column);
}

static int yyerror(YYLTYPE *loc, const char *str) {
    fprintf(stderr, "parse error: %s\n", str);
    return 0;
}

int main(int argc, char *argv[]) {
    if (argc == 2) {
        yy_scan_string(argv[1]);
    }

    if (yyparse()) {
        fprintf(stderr, "syntax error\n");
        return 1;
    }
    return 0;
}
