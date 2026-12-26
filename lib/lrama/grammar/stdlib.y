/**********************************************************************

  stdlib.y

  This is lrama's standard library. It provides a number of
  parameterized rule definitions, such as options and lists,
  that should be useful in a number of situations.

  Values

  * An action that only passes a value on, such as `{ $$ = $2; }`,
    makes the rule an alias of that symbol: the result has the symbol's
    type, so no tag is needed, even with %union.
  * An empty alternative without an action has the value zero.
  * A list has no value of its own, because C has no list type. The
    variants with extra parameters build one from the rules you pass:

      %rule %inline list_new(X) <node>       : X      { $$ = new_list(p, $1); };
      %rule %inline list_add(list, X) <node> : list X { $$ = list_append(p, $1, $2); };

      args: separated_nonempty_list(',', arg, list_new, list_add);

**********************************************************************/

%%

// -------------------------------------------------------------------
// Options

/*
 * program: option(X)
 *
 * =>
 *
 * program: option_X
 * option_X: %empty
 * option_X: X
 */
%rule option(X)
                : /* empty */
                | X { $$ = $1; }
                ;

/*
 * The same, with the rule to use when X is absent.
 *
 * program: option(X, none)
 *
 * =>
 *
 * program: option_X_none
 * option_X_none: none
 * option_X_none: X
 */
%rule option(X, none)
                : none { $$ = $1; }
                | X    { $$ = $1; }
                ;

/*
 * program: ioption(X)
 *
 * =>
 *
 * program: %empty
 * program: X
 *
 * It needs no reduction for an absent X, which removes the shift/reduce
 * conflict of `option(A) B C | B D`. Every use doubles the alternative.
 */
%rule %inline ioption(X)
                : /* empty */
                | X { $$ = $1; }
                ;

// -------------------------------------------------------------------
// Sequences
//
// These are inline: the caller's alternative contains the symbols
// themselves, so they add no reduction and cannot cause a conflict that
// the same alternative written by hand would not have.

/*
 * program: preceded(opening, X)
 *
 * =>
 *
 * program: opening X
 */
%rule %inline preceded(opening, X)
                : opening X { $$ = $2; }
                ;

/*
 * program: terminated(X, closing)
 *
 * =>
 *
 * program: X closing
 */
%rule %inline terminated(X, closing)
                : X closing { $$ = $1; }
                ;

/*
 * program: delimited(opening, X, closing)
 *
 * =>
 *
 * program: opening X closing
 */
%rule %inline delimited(opening, X, closing)
                : opening X closing { $$ = $2; }
                ;

// -------------------------------------------------------------------
// Lists
//
// Lists are left-recursive, so the parser stack does not grow with their
// length and a separator may follow the last element.

/*
 * program: list(X)
 *
 * =>
 *
 * program: list_X
 * list_X: %empty
 * list_X: list_X X
 *
 * The empty list is reduced before the first X. When that conflicts with an
 * alternative that starts with the same token, use ioption(nonempty_list(X)).
 */
%rule list(X)
                : /* empty */
                | list(X) X
                ;

/*
 * The same with a value: `empty` is a rule without symbols that gives the empty
 * list, and `append(list, X)` adds an element.
 */
%rule list(X, empty, append)
                : empty                             { $$ = $1; }
                | append(list(X, empty, append), X) { $$ = $1; }
                ;

/*
 * program: nonempty_list(X)
 *
 * =>
 *
 * program: nonempty_list_X
 * nonempty_list_X: X
 * nonempty_list_X: nonempty_list_X X
 */
%rule nonempty_list(X)
                : X
                | nonempty_list(X) X
                ;

/*
 * The same with a value: `first(X)` makes a list of one element.
 */
%rule nonempty_list(X, first, append)
                : first(X)                                   { $$ = $1; }
                | append(nonempty_list(X, first, append), X) { $$ = $1; }
                ;

/*
 * program: separated_nonempty_list(separator, X)
 *
 * =>
 *
 * program: separated_nonempty_list_separator_X
 * separated_nonempty_list_separator_X: X
 * separated_nonempty_list_separator_X: separated_nonempty_list_separator_X separator X
 */
%rule separated_nonempty_list(separator, X)
                : X
                | separated_nonempty_list(separator, X) separator X
                ;

/*
 * The same with a value. `append` receives the element without the separator,
 * so one pair of rules serves every kind of list.
 */
%rule separated_nonempty_list(separator, X, first, append)
                : first(X) { $$ = $1; }
                | append(separated_nonempty_list(separator, X, first, append), preceded(separator, X)) { $$ = $1; }
                ;

/*
 * program: separated_list(separator, X)
 *
 * =>
 *
 * program: option_separated_nonempty_list_separator_X
 * option_separated_nonempty_list_separator_X: %empty
 * option_separated_nonempty_list_separator_X: separated_nonempty_list_separator_X
 * separated_nonempty_list_separator_X: X
 * separated_nonempty_list_separator_X: separated_nonempty_list_separator_X separator X
 */
%rule %inline separated_list(separator, X)
                : option(separated_nonempty_list(separator, X))
                ;

/*
 * The same with a value. The builders are those of `list` and
 * `separated_nonempty_list`.
 */
%rule %inline separated_list(separator, X, empty, first, append)
                : option(separated_nonempty_list(separator, X, first, append), empty) { $$ = $1; }
                ;
