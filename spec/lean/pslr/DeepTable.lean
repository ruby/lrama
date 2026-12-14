import Product
/- Fixed 't' column from deep.ielr and deep.canonical-lr. -/
namespace Example
open Lac Static
def M : Machine where
  act q _ := match q with
    | 0 => .error
    | 1 => .error
    | 2 => .error
    | 3 => .error
    | 4 => .shift 10
    | 5 => .error
    | 6 => .reduce 3 1
    | 7 => .error
    | 8 => .shift 15
    | 9 => .reduce 0 2
    | 10 => .reduce 1 2
    | 11 => .reduce 1 2
    | 12 => .reduce 3 2
    | 13 => .reduce 3 2
    | 14 => .reduce 1 3
    | 15 => .reduce 1 3
    | 16 => .reduce 1 3
    | _ => .error
  go q a := match q, a with
    | 0, 1 => some 3
    | 0, 2 => some 4
    | 1, 3 => some 7
    | 2, 3 => some 8
    | 5, 3 => some 12
    | _, _ => none
def Q := List.range 17
end Example
