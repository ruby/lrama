import Product
import Weighted
namespace Static
open Lac

/-- A single precomputed finite automaton handles every depth. The options
    are finite shift, finite error, and no finite Boolean answer. -/
theorem eliminate {M : Machine} {Q : List Nat} (t : Nat) (closed : GotoClosed M Q) :
    ∃ D : Product.DFA, ∀ s : Stack, (∀ q ∈ s, q ∈ Q) →
      (∀ b : Bool, D.observe s = some b ↔ ∃ ks, Run M t s ks b) ∧
      (D.observe s = none ↔ ¬ ∃ ks b, Run M t s ks b) :=
  ⟨Product.generate M t Q, fun _ hs =>
    ⟨fun _ => Product.dfa_iff_run closed hs, Product.dfa_none_iff closed hs⟩⟩

/-- Cache a complete peak profile for each requested continuation, just
    like the output vector. This equation supplies the parent update. -/
def extendProfile (F : Summary) (P : Peaks) (old : Mode → Profile.Summary)
    (q : Nat) (m : Mode) : Profile.Summary :=
  Profile.prepend (P q m) (match F q m with
    | .pop d => old d
    | _ => (0, []))

def profiles (F : Summary) (P : Peaks) (s : Stack) : Mode → Profile.Summary :=
  s.reverse.foldl (extendProfile F P) (fun _ => (0, []))

theorem profile_eq (F : Summary) (P : Peaks) (s : Stack) (m : Mode) :
    profiles F P s m = Profile.compile (tracePeaks F P s m) := by
  induction s generalizing m with
  | nil => rfl
  | cons q s ih =>
    have e : profiles F P (q::s) = extendProfile F P (profiles F P s) q := by
      simp [profiles, List.foldl_append]
    rw [e, extendProfile, tracePeaks, Profile.compile]
    cases h : F q m <;> simp [ih,Profile.compile]

/-- A lookup cannot consume parser actions. Input items are the already
    updated ID, the headroom and the per-mode cached profiles. -/
def observeBounded (D : Product.DFA) (id : Nat) (a : Nat) (profile : Profile.Summary) :=
  if (Profile.lookup profile a).1 then none else D.output[id]?.getD none

theorem bounded_elimination {M : Machine} {Q : List Nat} {t a : Nat} {s : Stack} {b : Bool}
    (closed : GotoClosed M Q) (valid : ∀ q ∈ s, q ∈ Q) :
    let D := Product.generate M t Q
    let F := solution M t
    let P := peaks M t F (firstRank M t)
    observeBounded D (D.id s) a (profiles F P s .look) = some b ↔ Fits M t a .look s b := by
  let D := Product.generate M t Q
  have e : D.observe s = scan (solution M t) s .look := by
    unfold D Product.generate
    rw [Product.observe_eq (Product.emitted_closed t closed) valid (by simp [modes])]
    rw [table_scan closed valid (by simp [modes]), compiled_scan closed valid (by simp [modes])]
  simp only [Product.DFA.observe] at e
  dsimp only
  unfold observeBounded
  rw [profile_eq, e]
  exact computed_iff_fits (solution_ok M t)

end Static
