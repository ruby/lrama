import DeepTable
import Profile
namespace Example
open Lac Static

theorem closed : GotoClosed M Q := by
  intro q a r _ h
  simp only [M] at h
  split at h <;> cases h <;> decide +kernel

def prefixZ (p n : Nat) : Stack := List.replicate n 5 ++ [p,0]
def atX (p n : Nat) : Stack := 6 :: prefixZ p n
def atN (p r n : Nat) : Stack := (if n = 0 then r else 12) :: prefixZ p n

theorem gotoN (p r n : Nat) (h : (p = 1 ∧ r = 7) ∨ (p = 2 ∧ r = 8)) :
    afterPop M (prefixZ p n) 3 0 = some (atN p r n) := by
  cases n with
  | zero => rcases h with ⟨rfl,rfl⟩|⟨rfl,rfl⟩ <;> decide +kernel
  | succ n => rfl

theorem run_after_reduction (p r n : Nat) (b : Bool)
    (h : (p = 1 ∧ r = 7 ∧ b = false) ∨ (p = 2 ∧ r = 8 ∧ b = true)) :
    Run M 3 (atN p r n) (List.replicate n 2) b := by
  induction n with
  | zero =>
    rcases h with ⟨rfl,rfl,rfl⟩|⟨rfl,rfl,rfl⟩
    · exact .error (by rfl)
    · exact .shift (r := 15) (by rfl)
  | succ n ih =>
    have hg : (p = 1 ∧ r = 7) ∨ (p = 2 ∧ r = 8) := by
      rcases h with ⟨a,c,_⟩|⟨a,c,_⟩
      · exact Or.inl ⟨a,c⟩
      · exact Or.inr ⟨a,c⟩
    exact .reduce (a := 3) (k := 2) (by rfl) (gotoN p r n hg) ih

theorem trace (n : Nat) :
    Run M 3 (atX 1 n) (1 :: List.replicate n 2) false ∧
    Run M 3 (atX 2 n) (1 :: List.replicate n 2) true := by
  constructor
  · exact .reduce (a := 3) (by rfl) (gotoN 1 7 n (by simp)) (run_after_reduction 1 7 n false (by simp))
  · exact .reduce (a := 3) (by rfl) (gotoN 2 8 n (by simp)) (run_after_reduction 2 8 n true (by simp))

theorem member (p n : Nat) (hp : p = 1 ∨ p = 2) : ∀ q ∈ atX p n, q ∈ Q := by
  intro q h
  simp [atX,prefixZ,List.mem_replicate] at h
  simp [Q]
  omega

/-- A single finite table, independent of n, handles both prefixes. -/
theorem arbitrary_depth (n : Nat) :
    let D := Static.Product.generate M 3 Q
    D.observe (atX 1 n) = some false ∧ D.observe (atX 2 n) = some true := by
  exact ⟨(Static.Product.dfa_iff_run closed (member 1 n (by simp))).mpr ⟨_, (trace n).1⟩,
         (Static.Product.dfa_iff_run closed (member 2 n (by simp))).mpr ⟨_, (trace n).2⟩⟩

def eps : Machine := ⟨fun q _ => if q = 0 then .reduce 1 0 else .shift 2, fun _ _ => some 1⟩
def grow : Machine := ⟨fun _ _ => .reduce 1 0, fun _ _ => some 0⟩
def unit : Machine := ⟨fun _ _ => .reduce 1 1, fun _ _ => some 0⟩
theorem epsilon_ok : (Static.Product.generate eps 0 [0,1]).observe [0] = some true := by decide +kernel
theorem growth : (Static.Product.generate grow 0 [0]).observe [0] = none := by decide +kernel
theorem bounded_cycle : (Static.Product.generate unit 0 [0]).observe [0,0] = none := by decide +kernel
theorem no_growth_run : ¬ ∃ ks b, Run grow 0 [0] ks b := by
  have c : GotoClosed grow [0] := by intro q a r _ h; cases h; simp
  exact (Static.Product.dfa_none_iff c (by simp)).mp growth
theorem no_unit_run : ¬ ∃ ks b, Run unit 0 [0,0] ks b := by
  have c : GotoClosed unit [0] := by intro q a r _ h; cases h; simp
  exact (Static.Product.dfa_none_iff c (by simp)).mp bounded_cycle

end Example
