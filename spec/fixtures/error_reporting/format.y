%{
#include <stdio.h>
#include <string.h>
%}

%define parse.error custom
%locations
%token DIGIT BAD
%code provides {
  static int yylex(YYSTYPE *, YYLTYPE *);
  static void yyerror(YYLTYPE *, const char *);
}

%%

directive: '%' '%'
         | '%' width conversion
         | '%' '-' width conversion
         ;
width: %empty | '*' | digits;
digits: DIGIT | DIGIT digits;
conversion: 'd' | 'x';

%%

static char input[128];
static int cursor;

static int yylex(YYSTYPE *value, YYLTYPE *loc)
{
  int c = input[cursor];
  *value = c;
  loc->first_line = loc->last_line = 1;
  loc->first_column = cursor + 1;
  if (c) ++cursor;
  loc->last_column = cursor + 1;
  if ('0' <= c && c <= '9')
    {
      *value = c - '0';
      return DIGIT;
    }
  if (c == '!') return BAD;
  return c;
}

static void yyerror(YYLTYPE *loc, const char *message)
{
  (void)loc;
  fprintf(stderr, "%s\n", message);
}

static int yyreport_syntax_error(const yypcontext_t *ctx)
{
  int status = yysyntax_diagnostic_diagnose(ctx);
  return status < 0 ? YYENOMEM : 0;
}

int main(void)
{
  while (fgets(input, sizeof input, stdin))
    {
      int status;
      input[strcspn(input, "\n")] = '\0';
      cursor = 0;
      status = yyparse();
      if (status == 0) puts("accepted");
      if (status == 2) return status;
    }
  return ferror(stdin);
}
