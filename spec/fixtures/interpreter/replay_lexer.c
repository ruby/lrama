#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "replay_parser.h"

static int position;
static int at_eof;

int yylex(YYSTYPE *value, YYLTYPE *location)
{
    int token;

    memset(value, 0, sizeof *value);
    memset(location, 0, sizeof *location);
    if (at_eof)
        return 0;

    ++position;
    at_eof = scanf("%d", &token) != 1 || token == 0;
    return at_eof ? 0 : token;
}

void yyerror(YYLTYPE *location, const char *message)
{
    (void) location;
    (void) message;
    fprintf(stderr, "Reject at token %d\n", position);
    exit(1);
}

int main(void)
{
    yydebug = 1;
    return yyparse();
}
