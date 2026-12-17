%{

#include <stdio.h>
#include <stdlib.h>

#define YYMALLOC(size) (++*allocations, malloc(size))
#define YYFREE(ptr) (--*allocations, free(ptr))
#include "error_recovery.h"
#include "error_recovery-lexer.h"

static int yyerror(YYLTYPE *loc, int *allocations, const char *str);

static int normal_shift_seen;
static int recovery_shift_seen;
static int normal_shift_after_recovery_seen;
static int recovery_shift_pending;
static void before_shift(int recovery)
{
    recovery_shift_pending = recovery;
    if (recovery) recovery_shift_seen = 1;
}
static void after_shift(int *allocations)
{
    (void) allocations;
    if (recovery_shift_pending) {
        recovery_shift_pending = 0;
    }
    else {
        normal_shift_seen = 1;
        if (recovery_shift_seen) normal_shift_after_recovery_seen = 1;
    }
}
#define YY_BEFORE_SHIFT(parser, recovery) before_shift(recovery)

%}

%parse-param {int *allocations}
%after-shift after_shift

%union {
    int val;
}

%token <val> NUM
%type <val> expr
%left '+' '-'
%left '*' '/'

%locations

%error-token {
    $$ = 100;
} NUM

%%

program : /* empty */
     | expr
         {
           printf("=> %d (normal shift: %d, recovery shift: %d, "
                  "normal shift after recovery: %d)",
                  $1, normal_shift_seen, recovery_shift_seen, normal_shift_after_recovery_seen);
         }
     ;
expr : NUM
     | expr '+' expr { $$ = $1 + $3; }
     | expr '-' expr { $$ = $1 - $3; }
     | expr '*' expr { $$ = $1 * $3; }
     | expr '/' expr { $$ = $1 / $3; }
     | '(' expr ')'  { $$ = $2; }
     ;

%%

static int yyerror(YYLTYPE *loc, int *allocations, const char *str) {
    fprintf(stderr, "parse error: %s\n", str);
    return 0;
}

int main(int argc, char *argv[]) {
    int count = 0;
    int *allocations = &count;

    /* Keep a spare slot while testing growth from a logical capacity of one. */
    yy_repairs repair;
    repair.stack_length = 1;
    repair.states = (yy_state_t *) YYMALLOC(2 * sizeof(yy_state_t));
    repair.state = repair.states;
    *repair.state = 0;
    if (!yy_process_repairs(&repair, YYTRANSLATE('('), allocations) ||
        repair.state != repair.states + 1 || repair.stack_length < 2) {
        fprintf(stderr, "repair stack did not grow\n");
        return 1;
    }
    YYFREE(repair.states);

    if (argc == 2) {
        yy_scan_string(argv[1]);
    }

    if (yyparse(allocations)) {
        fprintf(stderr, "syntax error\n");
        return 1;
    }
    if (count != 0) {
        fprintf(stderr, "unreleased allocations: %d\n", count);
        return 1;
    }
    return 0;
}
