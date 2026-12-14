import CoreLac

namespace Static
open Lac

inductive Mode where
  | look
  | pending (a k : Nat)
  deriving DecidableEq, Repr

inductive Step where
  | done (b : Bool)
  | pop (d : Mode)
  | push (r : Nat)
  | stuck
  deriving DecidableEq, Repr

def toGoto (M : Machine) (q a : Nat) : Step :=
  match M.go q a with
  | some r => .push r
  | none => .stuck

def step (M : Machine) (t q : Nat) (m : Mode) : Step :=
  match m with
  | .look =>
    match M.act q t with
    | .shift _ => .done true
    | .error => .done false
    | .reduce a 0 => toGoto M q a
    | .reduce a (k+1) => .pop (.pending a k)
  | .pending a 0 => toGoto M q a
  | .pending a (k+1) => .pop (.pending a k)

inductive Exec (M : Machine) (t : Nat) : Mode → List Nat → Bool → Prop where
  | done {q m s b} (act : step M t q m = .done b) : Exec M t m (q :: s) b
  | pop {q m s d b} (act : step M t q m = .pop d) (next : Exec M t d s b) :
      Exec M t m (q :: s) b
  | push {q m s r b} (act : step M t q m = .push r) (next : Exec M t .look (r :: q :: s) b) :
      Exec M t m (q :: s) b

end Static
