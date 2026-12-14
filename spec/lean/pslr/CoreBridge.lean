import Model

/-!
Single-frame operations and the original reduction loop have the same
finite answers.  The pending mode carries exactly the rest of a reduction,
including its final GOTO when the remaining pop count is zero.
-/

namespace Static
open Lac

variable {M : Machine} {t q a k : Nat} {s u ks : Stack} {b : Bool}

private theorem reduce_step (h : M.act q t = .reduce a k) :
    step M t q .look = step M t q (.pending a k) := by
  cases k <;> simp [step, h]

private def legacy (M : Machine) (t : Nat) (s : Stack) (b : Bool) : Mode → Prop
  | .look => ∃ ks, Run M t s ks b
  | .pending a k => ∃ u, afterPop M s a k = some u ∧ ∃ ks, Run M t u ks b

private def tailSpec (M : Machine) (t q : Nat) (s : Stack) (b : Bool) : Step → Prop
  | .done c => c = b
  | .pop d => legacy M t s b d
  | .push r => ∃ ks, Run M t (r :: q :: s) ks b
  | .stuck => False

private theorem finish_pending
    (h : tailSpec M t q s b (step M t q (.pending a k))) :
    legacy M t (q :: s) b (.pending a k) := by
  cases k with
  | succ k => exact h
  | zero =>
    cases hg : M.go q a with
    | none => simp [step, toGoto, hg, tailSpec] at h
    | some r =>
      exact ⟨r :: q :: s, by simp [afterPop, hg], by simpa [step, toGoto, hg, tailSpec] using h⟩

private theorem finish_step {m : Mode}
    (h : tailSpec M t q s b (step M t q m)) :
    legacy M t (q :: s) b m := by
  cases m with
  | pending => exact finish_pending h
  | look =>
    cases ha : M.act q t with
    | shift r =>
      have hb : true = b := by simpa [step, ha, tailSpec] using h
      subst b
      exact ⟨[], .shift ha⟩
    | error =>
      have hb : false = b := by simpa [step, ha, tailSpec] using h
      subst b
      exact ⟨[], .error ha⟩
    | reduce a k =>
      rw [reduce_step ha] at h
      obtain ⟨u,go,ks,run⟩ := finish_pending h
      exact ⟨k :: ks, .reduce ha go run⟩

private theorem exec_to_legacy {m : Mode} (h : Exec M t m s b) :
    legacy M t s b m := by
  induction h with
  | done act => apply finish_step; rw [act]; rfl
  | pop act _ ih => apply finish_step; rw [act]; exact ih
  | push act _ ih => apply finish_step; rw [act]; exact ih

private theorem pending_exec (go : afterPop M s a k = some u)
    (h : Exec M t .look u b) : Exec M t (.pending a k) s b := by
  induction k generalizing s with
  | zero =>
    cases s with
    | nil => simp [afterPop] at go
    | cons q s =>
      cases hg : M.go q a with
      | none => simp [afterPop,hg] at go
      | some r =>
        simp [afterPop,hg] at go
        subst u
        exact .push (r := r) (by simp [step,toGoto,hg]) h
  | succ k ih =>
    cases s with
    | nil => simp [afterPop] at go
    | cons q s => exact .pop rfl (ih go)

private theorem same_step {m d : Mode} (e : step M t q m = step M t q d)
    (h : Exec M t d (q :: s) b) : Exec M t m (q :: s) b := by
  cases h with
  | done a => exact .done (e.trans a)
  | pop a next => exact .pop (e.trans a) next
  | push a next => exact .push (e.trans a) next

theorem run_to_exec (h : Run M t s ks b) : Exec M t .look s b := by
  induction h with
  | shift a => exact .done (by simp [step,a])
  | error a => exact .done (by simp [step,a])
  | reduce a go _ ih => exact same_step (reduce_step a) (pending_exec go ih)

theorem exec_iff : Exec M t .look s b ↔ ∃ ks, Run M t s ks b :=
  ⟨fun h => exec_to_legacy h, fun ⟨_,run⟩ => run_to_exec run⟩

end Static
