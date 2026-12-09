%{

#define YYDEBUG 1
#include <stdio.h>
#include <stdlib.h>
#include "eliminate_unit_rules_hooks.h"
#include "eliminate_unit_rules_hooks-lexer.h"

static int yyerror(YYLTYPE *loc, const char *str);

/* A value stack kept by the hooks, as Ruby's Ripper does.  */
extern int last_val;
static int own[100];
static int own_top = 0;
static int own_lvalue;
static int reduces = 0;

#define OWN(i) (own[own_top + (i)])

static void
after_shift(void)
{
    own[own_top++] = last_val;
}

static void
before_reduce(int len)
{
    /* Initialize $$ with $1.  */
    own_lvalue = len ? OWN(-len) : 0;
    reduces++;
}

static void
after_reduce(int len)
{
    own_top -= len;
    own[own_top++] = own_lvalue;
}

static void
after_shift_error_token(void)
{
    own[own_top++] = -1;
}

static void
after_pop_stack(int len)
{
    own_top -= len;
}

%}

%union {
    int val;
}

%after-shift after_shift
%before-reduce before_reduce
%after-reduce after_reduce
%after-shift-error-token after_shift_error_token
%after-pop-stack after_pop_stack

%token <val> NUM
%type <val> program expr term factor

%locations

%%

/* The stack of the hooks matches the value stack, with or without the option.  */
program : expr { printf("=> %d (%d) depth %d", $1, OWN($:1), own_top); }
        ;
expr : term
     | expr '+' term { $$ = $1 + $3; own_lvalue = OWN($:1) + OWN($:3); }
     ;
term : factor
     | term '*' factor { $$ = $1 * $3; own_lvalue = OWN($:1) * OWN($:3); }
     ;
factor : NUM
       | '(' expr ')' { $$ = $2; own_lvalue = OWN($:2); }
       | '(' error ')' { printf("error (%d) ", OWN($:2)); $$ = 0; own_lvalue = 0; }
       ;

%%

static int yyerror(YYLTYPE *loc, const char *str) {
    fprintf(stderr, "parse error: %s\n", str);
    return 0;
}

int main(int argc, char *argv[]) {
    if (argc == 2) {
        yy_scan_string(argv[1]);
    }

    yydebug = getenv("YYDEBUG") != NULL;
    int result = yyparse();
    /* The hooks see fewer reductions with the option.  */
    printf(" reduces %d\n", reduces);
    if (result) {
        fprintf(stderr, "syntax error\n");
        return 1;
    }
    return 0;
}
