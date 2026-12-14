import Std

/-!
Exact loop semantics on a resolved table. Stacks are top first.
A derivation records the exact sequence of RHS lengths, including zero.
The final shift is a decision: it does not push or invoke the lexer.
-/
namespace Lac

abbrev Stack := List Nat

inductive Act where
  | shift (target : Nat)
  | error
  | reduce (lhs len : Nat)
  deriving Repr, DecidableEq

structure Machine where
  act : Nat → Nat → Act
  go : Nat → Nat → Option Nat

def afterPop (M : Machine) (s : Stack) (a k : Nat) : Option Stack :=
  match s.drop k with
  | [] => none
  | p :: ps => (M.go p a).map (fun r => r :: p :: ps)

inductive Run (M : Machine) (t : Nat) : Stack → List Nat → Bool → Prop where
  | shift {q r : Nat} {s : Stack} (h : M.act q t = .shift r) :
      Run M t (q :: s) [] true
  | error {q : Nat} {s : Stack} (h : M.act q t = .error) :
      Run M t (q :: s) [] false
  | reduce {q a k : Nat} {s s' : Stack} {ks : List Nat} {b : Bool}
      (h : M.act q t = .reduce a k)
      (step : afterPop M (q :: s) a k = some s')
      (tail : Run M t s' ks b) :
      Run M t (q :: s) (k :: ks) b

def Good (M : Machine) (t : Nat) (s : Stack) (b : Bool) : Prop :=
  ∃ ks, Run M t s ks b ∧ ∀ k ∈ ks, 0 < k

end Lac
