import CoreBridge

/-!
Exact finite-answer semantics of a precomputed single-frame transition table.
A blocked cell has no finite Boolean answer. This includes both malformed
operations and infinite computations. It is not a syntax error.
-/

namespace Static
open Lac

inductive Exit where
  | done (b : Bool)
  | pop (d : Mode)
  | blocked
  deriving DecidableEq, Repr

abbrev Summary := Nat → Mode → Exit
abbrev Rank := Nat → Mode → Nat

def transfer (F : Summary) (q : Nat) : Step → Exit
  | .done b => .done b
  | .pop d => .pop d
  | .stuck => .blocked
  | .push r =>
    match F r .look with
    | .pop d => F q d
    | other => other

structure WellFormed (M : Machine) (t : Nat) (F : Summary) (rank : Rank) : Prop where
  eqn : ∀ q m, F q m = transfer F q (step M t q m)
  child : ∀ q m r, step M t q m = .push r → F q m ≠ .blocked →
    rank r .look < rank q m
  cont : ∀ q m r d, step M t q m = .push r → F q m ≠ .blocked →
    F r .look = .pop d → rank q d < rank q m

/-- The evaluator can only move down the original stack. No virtual frame is pushed. -/
def scan (F : Summary) : List Nat → Mode → Option Bool
  | [], _ => none
  | q :: s, m =>
    match F q m with
    | .done b => some b
    | .pop d => scan F s d
    | .blocked => none

variable {M : Machine} {t q r : Nat} {F : Summary} {rank : Rank}
         {s : Stack} {m : Mode} {b : Bool}

/-- Expansion of a push preserves the scan result, even when it is blocked. -/
theorem scan_push (eqn : ∀ p d, F p d = transfer F p (step M t p d))
    (act : step M t q m = .push r) :
    scan F (q :: s) m = scan F (r :: q :: s) .look := by
  have h := eqn q m
  rw [act] at h
  cases child : F r .look <;> simp [transfer, child] at h <;>
    simp [scan, child, h]

/-- Completeness needs only the equations. An actual finite execution
    cannot be hidden behind a blocked cell. -/
theorem scan_complete (eqn : ∀ p d, F p d = transfer F p (step M t p d))
    (h : Exec M t m s b) : scan F s m = some b := by
  induction h with
  | @done q m s b act =>
    have e := eqn q m
    rw [act] at e
    simp [scan, e, transfer]
  | @pop q m s d b act _ ih =>
    have e := eqn q m
    rw [act] at e
    simp [scan, e, transfer, ih]
  | push act _ ih =>
    rw [scan_push eqn act]
    exact ih

/-- Meaning of the first return from a segment, supplied with a complete
    execution of the remaining original stack when such a return is needed. -/
private def resumes (M : Machine) (t : Nat) (s : Stack) (b : Bool) : Exit → Prop
  | .done c => c = b
  | .pop d => Exec M t d s b
  | .blocked => False

/-- Reconstruct the entire computation above one original frame. Internal
    calls may push arbitrarily many states, but their proof ranks decrease. -/
private theorem replay (wf : WellFormed M t F rank) {q : Nat} {m : Mode} {s : Stack}
    (ok : resumes M t s b (F q m)) : Exec M t m (q :: s) b := by
  have nb : F q m ≠ .blocked := by
    intro e
    rw [e] at ok
    exact ok
  have e := wf.eqn q m
  cases act : step M t q m with
  | done c =>
    rw [act] at e
    rw [e] at ok
    have eq : c = b := ok
    subst c
    exact .done act
  | pop d =>
    rw [act] at e
    rw [e] at ok
    exact .pop act ok
  | stuck =>
    rw [act] at e
    exact False.elim (nb e)
  | push r =>
    have smaller := wf.child q m r act nb
    rw [act] at e
    apply Exec.push act
    apply replay wf
    cases child : F r .look with
    | blocked =>
      simp [transfer, child] at e
      exact False.elim (nb e)
    | done c =>
      simp [transfer, child] at e
      rwa [e] at ok
    | pop d =>
      have smaller' := wf.cont q m r d act nb child
      simp [transfer, child] at e
      rw [e] at ok
      exact replay wf ok
termination_by rank q m
decreasing_by all_goals assumption

/-- Soundness uses rank descent to rule out spurious circular justifications. -/
theorem scan_sound (wf : WellFormed M t F rank)
    (h : scan F s m = some b) : Exec M t m s b := by
  induction s generalizing m with
  | nil => simp [scan] at h
  | cons q s ih =>
    apply replay wf
    cases cell : F q m with
    | blocked => simp [scan, cell] at h
    | done c => simpa [scan, cell, resumes] using h
    | pop d => exact ih (m := d) (by simpa [scan, cell] using h)

theorem scan_iff_exec (wf : WellFormed M t F rank) :
    scan F s m = some b ↔ Exec M t m s b :=
  ⟨scan_sound wf, scan_complete wf.eqn⟩

/-- Exact equivalence for any Boolean answer, including finite syntax errors. -/
theorem scan_iff_run (wf : WellFormed M t F rank) :
    scan F s .look = some b ↔ ∃ ks, Run M t s ks b :=
  (scan_iff_exec wf).trans exec_iff

theorem scan_none_iff (wf : WellFormed M t F rank) :
    scan F s .look = none ↔ ¬ ∃ ks b, Run M t s ks b := by
  constructor
  · rintro e ⟨ks,b,h⟩
    have answer := (scan_iff_run wf).mpr ⟨ks,h⟩
    rw [e] at answer
    contradiction
  · intro no
    cases h : scan F s .look with
    | none => rfl
    | some b =>
      obtain ⟨ks,run⟩ := (scan_iff_run wf).mp h
      exact False.elim (no ⟨ks,b,run⟩)

end Static
