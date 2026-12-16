import Hidama.Types
import Hidama.Storage
/-!
# hidama — FDB's standard tuple layer, the store's key and value codec (spec)

Every key and value of the relational store is a tuple in FDB's tuple layer (`design/tuple.md` in
apple/foundationdb), the encoding the Java, Go and Ruby bindings and fdbclient's C++ `Tuple` share. Any FDB client unpacks the store with its own tuple layer. The store uses six type families,
each named by the type code FDB's Java binding (`TupleUtil.getCodeFor`) gives it:

| family  | codes         | why the store needs it                                                 |
|---------|---------------|------------------------------------------------------------------------|
| bytes   | `0x01`        | content addresses (SHA-512/256), opaque payloads; raw bytes are never `0x02` |
| string  | `0x02`        | names: relations, rule text, accounts                                   |
| nested  | `0x05`        | tuple-valued columns, such as a schema row's column types                |
| integer | `0x0C`–`0x1C` | ids, spaces, versions, ticks; any magnitude below 2^64, so every u64 and i64 |
| double  | `0x21`        | IEEE binary64 by bit pattern, ordered as IEEE `totalOrder`              |
| boolean | `0x26` `0x27` | flags                                                                   |

Left out: null `0x00` (an absent attribute is a missing satellite fact), float32 `0x20` (binary64
holds every binary32 exactly), the arbitrary-precision integers `0x0B`/`0x1D`, UUID `0x30`,
versionstamps `0x33`, and the user codes `0x40`–`0x4F`. The decoder rejects them, and it accepts only
canonical bytes: minimal integers, valid UTF-8, terminated payloads. So equal tuples are equal bytes.

Byte strings and strings are not byte-prefix-free (`01 61 00` begins `01 61 00 FF 00`); the other
four families are. Decoding stays unambiguous, and a subspace `[pack p, pack p ++ [0xFF])` holds
exactly the tuples that extend `p`, because no type code is `0xFF`.

At ±(2^64 − 1) the store takes the eight-byte form. `design/tuple.md` gives `0x0C`–`0x1C` to every
magnitude of up to eight bytes and reserves `0x0B`/`0x1D` for 9 to 255 bytes, so 2^64 − 1 is `1C FF…`
and −(2^64 − 1) is `0C 00…`, as Java (`TupleUtil.java:330,343`), Go (`tuple.go:261,291,306`) and Ruby
(`fdbtuple.rb:205,217`) write them; the paths are under `bindings/` in the fork,
`V-Sekai-fire/datasource-foundationdb` at `594c0e7392`. A decoder that also took the
arbitrary-precision spellings `1D 08 FF…` and `0B F7 00…` would give one tuple two keys, so the store
rejects them (`integer_edge`).
-/
namespace Hidama.TupleCodec

open Hidama.Storage (keyCompare byteCmp keyLe keyLt)

/-! ## Elements -/

inductive TypeFamily where
  | bytes | string | nested | integer | double | boolean
  deriving DecidableEq, Repr, Inhabited

def TypeFamily.code : TypeFamily → Nat
  | .bytes => 0x01
  | .string => 0x02
  | .nested => 0x05
  | .integer => 0x14
  | .double => 0x21
  | .boolean => 0x26

def TypeFamily.codeRange : TypeFamily → Nat × Nat
  | .integer => (0x0C, 0x1C)
  | .boolean => (0x26, 0x27)
  | family => (family.code, family.code)

def familyOfCode (code : UInt8) : Option TypeFamily :=
  match code with
  | 0x01 => some .bytes
  | 0x02 => some .string
  | 0x05 => some .nested
  | 0x21 => some .double
  | 0x26 | 0x27 => some .boolean
  | _ =>
      if TypeFamily.integer.codeRange.1 ≤ code.toNat ∧ code.toNat ≤ TypeFamily.integer.codeRange.2 then
        some .integer
      else none

/-- One tuple element. A double is its IEEE binary64 bit pattern, so `-0.0` and each NaN payload
    are distinct elements, as their encodings are. -/
inductive Element where
  | bytes (value : List UInt8)
  | string (value : String)
  | nested (elements : List Element)
  | integer (value : Int)
  | double (bits : UInt64)
  | boolean (value : Bool)
  deriving Repr, BEq, Inhabited

def Element.family : Element → TypeFamily
  | .bytes _ => .bytes
  | .string _ => .string
  | .nested _ => .nested
  | .integer _ => .integer
  | .double _ => .double
  | .boolean _ => .boolean

mutual
def Element.valid : Element → Bool
  | .integer value => decide (value.natAbs < 2 ^ 64)
  | .nested elements => validElements elements
  | .bytes _ | .string _ | .double _ | .boolean _ => true

def validElements : List Element → Bool
  | [] => true
  | element :: rest => element.valid && validElements rest
end

/-- Stuff each `0x00` to `0x00 0xFF`, so a `0x00` that `0xFF` does not follow ends the payload. -/
def escape : List UInt8 → List UInt8
  | [] => []
  | b :: rest => if b = 0 then 0 :: 0xFF :: escape rest else b :: escape rest

def parseElem : List UInt8 → Option (List UInt8 × List UInt8)
  | [] => none
  | b :: rest =>
      if b = 0 then
        match rest with
        | [] => some ([], [])
        | c :: rest2 =>
            if c = 0xFF then (parseElem rest2).map (fun p => (0 :: p.1, p.2))
            else some ([], c :: rest2)
      else (parseElem rest).map (fun p => (b :: p.1, p.2))

def utf8Bytes (text : String) : List UInt8 := text.toUTF8.data.toList

def stringOfUtf8 (bytes : List UInt8) : Option String := String.fromUTF8? ⟨bytes.toArray⟩

def bigEndian : Nat → Nat → List UInt8
  | 0, _ => []
  | width + 1, value => UInt8.ofNat (value / 256 ^ width) :: bigEndian width (value % 256 ^ width)

def readBigEndian : Nat → List UInt8 → Option (Nat × List UInt8)
  | 0, rest => some (0, rest)
  | _ + 1, [] => none
  | width + 1, byte :: rest =>
      (readBigEndian width rest).map fun (low, after) => (byte.toNat * 256 ^ width + low, after)

def byteLength (magnitude : Nat) : Nat :=
  if magnitude = 0 then 0 else byteLength (magnitude / 256) + 1
termination_by magnitude
decreasing_by omega

def integerWidth (value : Int) : Nat := byteLength value.natAbs

def integerCode (value : Int) : Nat :=
  if value < 0 then 0x14 - integerWidth value else 0x14 + integerWidth value

/-- A negative value is stored as the one's complement of its magnitude, so it sorts upward. -/
def integerPayload (value : Int) : Nat :=
  if value < 0 then 256 ^ integerWidth value - 1 - value.natAbs else value.natAbs

def encodeInteger (value : Int) : List UInt8 :=
  UInt8.ofNat (integerCode value) :: bigEndian (integerWidth value) (integerPayload value)

/-- Outside `0x0C`–`0x1C` the code would name a magnitude of nine or more bytes, as the
    arbitrary-precision spellings `0x1D`/`0x0B` of ±(2^64 − 1) do, so it is rejected here and not only
    by `familyOfCode`. A magnitude with a spare leading byte is not canonical, so it is rejected too. -/
def parseInteger (code : Nat) (input : List UInt8) : Option (Int × List UInt8) :=
  if code < TypeFamily.integer.codeRange.1 ∨ TypeFamily.integer.codeRange.2 < code then none
  else
    match compare code 0x14 with
    | .eq => some (0, input)
    | .gt =>
        (readBigEndian (code - 0x14) input).bind fun (magnitude, after) =>
          if 256 ^ (code - 0x14 - 1) ≤ magnitude then some (Int.ofNat magnitude, after) else none
    | .lt =>
        (readBigEndian (0x14 - code) input).bind fun (complement, after) =>
          if complement + 256 ^ (0x14 - code - 1) < 256 ^ (0x14 - code) then
            some (-Int.ofNat (256 ^ (0x14 - code) - 1 - complement), after)
          else none

/-- FDB's order-preserving form of a binary64: flip the sign bit of a positive, every bit of a
    negative (`design/tuple.md`), written as arithmetic on the bit pattern. -/
def orderedDouble (bits : UInt64) : Nat :=
  if bits.toNat < 2 ^ 63 then bits.toNat + 2 ^ 63 else 2 ^ 64 - 1 - bits.toNat

def doubleOfOrdered (ordered : Nat) : UInt64 :=
  UInt64.ofNat (if 2 ^ 63 ≤ ordered then ordered - 2 ^ 63 else 2 ^ 64 - 1 - ordered)

/-! ## The codec -/

mutual
def encodeElement : Element → List UInt8
  | .bytes value => 0x01 :: escape value ++ [0x00]
  | .string value => 0x02 :: escape (utf8Bytes value) ++ [0x00]
  | .nested elements => 0x05 :: pack elements ++ [0x00]
  | .integer value => encodeInteger value
  | .double bits => 0x21 :: bigEndian 8 (orderedDouble bits)
  | .boolean false => [0x26]
  | .boolean true => [0x27]

def pack : List Element → Key
  | [] => []
  | element :: rest => encodeElement element ++ pack rest
end

mutual
/-- `fuel` bounds the nesting so the recursion is structural. -/
def parseElement : Nat → List UInt8 → Option (Element × List UInt8)
  | 0, _ => none
  | _ + 1, [] => none
  | fuel + 1, code :: rest =>
      match familyOfCode code with
      | some .bytes => (parseElem rest).map fun (value, after) => (.bytes value, after)
      | some .string =>
          (parseElem rest).bind fun (value, after) =>
            (stringOfUtf8 value).map fun text => (.string text, after)
      | some .nested => (parseNested fuel rest).map fun (elements, after) => (.nested elements, after)
      | some .integer => (parseInteger code.toNat rest).map fun (value, after) => (.integer value, after)
      | some .double =>
          (readBigEndian 8 rest).map fun (ordered, after) => (.double (doubleOfOrdered ordered), after)
      | some .boolean => some (.boolean (code == 0x27), rest)
      | none => none

/-- `0x00 0xFF` inside a nested tuple is a null, which the store never writes. -/
def parseNested : Nat → List UInt8 → Option (List Element × List UInt8)
  | 0, _ => none
  | _ + 1, [] => none
  | fuel + 1, byte :: rest =>
      if byte = 0 then
        match rest with
        | [] => some ([], [])
        | next :: after => if next = 0xFF then none else some ([], next :: after)
      else
        (parseElement fuel (byte :: rest)).bind fun (element, after) =>
          (parseNested fuel after).map fun (elements, remaining) => (element :: elements, remaining)
end

def parseTuple : Nat → List UInt8 → Option (List Element)
  | 0, _ => none
  | _ + 1, [] => some []
  | fuel + 1, byte :: rest =>
      (parseElement fuel (byte :: rest)).bind fun (element, after) =>
        (parseTuple fuel after).map (element :: ·)

def unpack (key : Key) : Option (List Element) := parseTuple (key.length + 1) key

/-! ## FDB's tuple order -/

/-- IEEE 754 `totalOrder` on binary64 bit patterns: negatives below positives, `-0.0 < +0.0`, NaNs
    outermost by payload. `design/tuple.md` calls FDB's double order this. -/
def compareDouble (a b : UInt64) : Ordering :=
  match decide (a.toNat < 2 ^ 63), decide (b.toNat < 2 ^ 63) with
  | true, true => compare a.toNat b.toNat
  | false, false => compare b.toNat a.toNat
  | true, false => .gt
  | false, true => .lt

def compareBoolean : Bool → Bool → Ordering
  | false, true => .lt
  | true, false => .gt
  | _, _ => .eq

mutual
def compareElement : Element → Element → Ordering
  | .bytes a, .bytes b => keyCompare a b
  | .string a, .string b => keyCompare (utf8Bytes a) (utf8Bytes b)
  | .nested a, .nested b => compareElements a b
  | .integer a, .integer b => compare a b
  | .double a, .double b => compareDouble a b
  | .boolean a, .boolean b => compareBoolean a b
  | a, b => compare a.family.code b.family.code

def compareElements : List Element → List Element → Ordering
  | [], [] => .eq
  | [], _ :: _ => .lt
  | _ :: _, [] => .gt
  | a :: as, b :: bs => (compareElement a b).then (compareElements as bs)
end

/-! ## The tuple of byte strings -/

abbrev Tuple := List (List UInt8)

def encElem (e : List UInt8) : Key := encodeElement (.bytes e)

def encode : Tuple → Key
  | [] => []
  | e :: es => encElem e ++ encode es

def Element.asBytes : Element → Option (List UInt8)
  | .bytes value => some value
  | _ => none

def decodeFuel (fuel : Nat) (input : List UInt8) : Option Tuple :=
  (parseTuple fuel input).bind (·.mapM Element.asBytes)

def decode (k : Key) : Option Tuple :=
  decodeFuel (k.length + 1) k

def lexLt : List UInt8 → List UInt8 → Bool
  | [], [] => false
  | [], _ :: _ => true
  | _ :: _, [] => false
  | x :: xs, y :: ys =>
      if x.toNat < y.toNat then true
      else if y.toNat < x.toNat then false
      else lexLt xs ys

def tupleLt : Tuple → Tuple → Bool
  | [], [] => false
  | [], _ :: _ => true
  | _ :: _, [] => false
  | x :: xs, y :: ys =>
      if lexLt x y then true
      else if lexLt y x then false
      else tupleLt xs ys

/-! ## Proofs: payloads -/

theorem byteCmp_eq_compare (a b : UInt8) : byteCmp a b = compare a.toNat b.toNat := by
  rw [Nat.compare_eq_ite_lt]; rfl

@[simp] theorem keyCompare_nil_nil : keyCompare [] [] = .eq := rfl
@[simp] theorem keyCompare_nil_cons (b : UInt8) (bs : List UInt8) : keyCompare [] (b :: bs) = .lt := rfl
@[simp] theorem keyCompare_cons_nil (a : UInt8) (as : List UInt8) : keyCompare (a :: as) [] = .gt := rfl

theorem keyCompare_cons (a b : UInt8) (as bs : List UInt8) :
    keyCompare (a :: as) (b :: bs) = (byteCmp a b).then (keyCompare as bs) := by
  simp only [keyCompare]
  cases byteCmp a b <;> rfl

@[simp] theorem byteCmp_self (a : UInt8) : byteCmp a a = .eq := by
  rw [byteCmp_eq_compare, Nat.compare_eq_ite_lt]; simp

theorem toNat_pos_of_ne_zero {b : UInt8} (hb : b ≠ 0) : 0 < b.toNat := by
  have : b.toNat ≠ 0 := fun e => hb (UInt8.toNat_inj.mp (by simpa using e))
  omega

theorem toNat_lt_of_ne_ff {c : UInt8} (hc : c ≠ 0xFF) : c.toNat < 255 := by
  have h1 := c.toNat_lt
  have h2 : c.toNat ≠ 255 := fun e => hc (UInt8.toNat_inj.mp (by simpa using e))
  omega

theorem keyCompare_append_left (p a b : List UInt8) :
    keyCompare (p ++ a) (p ++ b) = keyCompare a b := by
  induction p with
  | nil => rfl
  | cons c p ih => rw [List.cons_append, List.cons_append, keyCompare_cons, ih, byteCmp_self]; rfl

@[simp] theorem keyCompare_self (a : List UInt8) : keyCompare a a = .eq := by
  induction a with
  | nil => rfl
  | cons c a ih => rw [keyCompare_cons, ih, byteCmp_self]; rfl

theorem keyCompare_eq_iff (a b : List UInt8) : keyCompare a b = .eq ↔ a = b := by
  induction a generalizing b with
  | nil => cases b <;> simp
  | cons x xs ih =>
      cases b with
      | nil => simp
      | cons y ys =>
          rw [keyCompare_cons, Ordering.then_eq_eq, ih, byteCmp_eq_compare, Nat.compare_eq_eq]
          simp [UInt8.toNat_inj]

theorem keyCompare_swap (a b : List UInt8) : keyCompare b a = (keyCompare a b).swap := by
  induction a generalizing b with
  | nil => cases b <;> rfl
  | cons x xs ih =>
      cases b with
      | nil => rfl
      | cons y ys =>
          rw [keyCompare_cons, keyCompare_cons, ih, Ordering.swap_then, byteCmp_eq_compare,
            byteCmp_eq_compare, Nat.compare_swap]

/-- Below `0xFF`: what a terminator leaves for the next element never reaches it. -/
theorem keyCompare_lt_of_head (r rest : List UInt8) (h : r.head? ≠ some 0xFF) :
    keyCompare r (0xFF :: rest) = .lt := by
  cases r with
  | nil => rfl
  | cons c r =>
      have hc : c.toNat < 255 := toNat_lt_of_ne_ff fun e => h (by simp [e])
      rw [keyCompare_cons, byteCmp_eq_compare, show (0xFF : UInt8).toNat = 255 from rfl,
        (Nat.compare_eq_lt).mpr hc]
      rfl

theorem parseElem_cons_ne (a : UInt8) (t : List UInt8) (ha : a ≠ 0) :
    parseElem (a :: t) = (parseElem t).map (fun p => (a :: p.1, p.2)) := by
  rw [parseElem.eq_def]; simp [ha]

/-- Parsing an escaped payload off the front recovers it, provided the byte after its terminator is
    not `0xFF` (no type code is). The untyped codec's `0x00 0x01` terminator needed no proviso. -/
theorem parseElem_escape (e : List UInt8) :
    ∀ rest, rest.head? ≠ some 0xFF → parseElem (escape e ++ 0 :: rest) = some (e, rest) := by
  induction e with
  | nil =>
      intro rest hrest
      cases rest with
      | nil => simp [escape, parseElem]
      | cons c rest =>
          have hc : c ≠ 0xFF := fun e => hrest (by simp [e])
          simp [escape, parseElem, hc]
  | cons a e ih =>
      intro rest hrest
      by_cases ha : a = 0
      · subst ha; simp [escape, parseElem, ih rest hrest]
      · have hW : escape (a :: e) ++ 0 :: rest = a :: (escape e ++ 0 :: rest) := by
          simp [escape, ha]
        rw [hW, parseElem_cons_ne a _ ha, ih rest hrest]; rfl

/-- The proviso is needed: `0x00 0xFF` is an escaped `0x00`, not a terminator. The untyped
    codec's statement over `escape e ++ [0x00, 0x01]` is false under the standard. -/
theorem parseElem_escape_proviso_needed :
    parseElem (escape [] ++ 0 :: [0xFF]) ≠ some ([], [0xFF]) ∧
      parseElem (escape [] ++ 0 :: 1 :: []) ≠ some ([], []) := by decide

theorem parseElem_some (input : List UInt8) :
    ∀ e rest, parseElem input = some (e, rest) →
      input = escape e ++ 0 :: rest ∧ rest.head? ≠ some 0xFF := by
  induction input using parseElem.induct with
  | case1 => intro e rest h; simp [parseElem] at h
  | case2 =>
      intro e r h; simp [parseElem] at h; obtain ⟨rfl, rfl⟩ := h; simp [escape]
  | case3 rest2 ih =>
      intro e r h
      simp only [parseElem, ite_true, Option.map_eq_some_iff] at h
      obtain ⟨⟨e', r'⟩, hp, he⟩ := h
      simp only [Prod.mk.injEq] at he; obtain ⟨rfl, rfl⟩ := he
      obtain ⟨h1, h2⟩ := ih e' r' hp
      exact ⟨by simp [escape, h1], h2⟩
  | case4 c rest2 hc =>
      intro e r h
      simp [parseElem, hc] at h; obtain ⟨rfl, rfl⟩ := h
      exact ⟨by simp [escape], by simp [hc]⟩
  | case5 b rest hb ih =>
      intro e r h
      rw [parseElem_cons_ne b rest hb, Option.map_eq_some_iff] at h
      obtain ⟨⟨e', r'⟩, hp, he⟩ := h
      simp only [Prod.mk.injEq] at he; obtain ⟨rfl, rfl⟩ := he
      obtain ⟨h1, h2⟩ := ih e' r' hp
      exact ⟨by simp [escape, hb, h1], h2⟩

theorem keyCompare_escape (x y ra rb : List UInt8)
    (hra : ra.head? ≠ some 0xFF) (hrb : rb.head? ≠ some 0xFF) :
    keyCompare (escape x ++ 0 :: ra) (escape y ++ 0 :: rb)
      = (keyCompare x y).then (keyCompare ra rb) := by
  induction x generalizing y with
  | nil =>
      cases y with
      | nil => simp [escape, keyCompare_cons]
      | cons b y =>
          by_cases hb : b = 0
          · subst hb
            simp [escape, keyCompare_cons, keyCompare_lt_of_head ra _ hra]
          · simp [escape, hb, keyCompare_cons, byteCmp_eq_compare, Nat.compare_eq_ite_lt,
              toNat_pos_of_ne_zero hb]
  | cons a x ih =>
      cases y with
      | nil =>
          by_cases ha : a = 0
          · subst ha
            have h := keyCompare_lt_of_head rb (escape x ++ 0 :: ra) hrb
            have e1 : escape (0 :: x) ++ 0 :: ra = 0 :: 0xFF :: (escape x ++ 0 :: ra) := by
              simp [escape]
            rw [e1, show escape ([] : List UInt8) ++ 0 :: rb = 0 :: rb from rfl, keyCompare_cons,
              byteCmp_self, Ordering.eq_then, keyCompare_swap, h]
            rfl
          · simp [escape, ha, keyCompare_cons, byteCmp_eq_compare, Nat.compare_eq_ite_lt,
              toNat_pos_of_ne_zero ha]
      | cons b y =>
          rw [keyCompare_cons, Ordering.then_assoc, ← ih y]
          by_cases ha : a = 0 <;> by_cases hb : b = 0
          · subst ha; subst hb; simp [escape, keyCompare_cons]
          · subst ha
            simp [escape, hb, keyCompare_cons, byteCmp_eq_compare, Nat.compare_eq_ite_lt,
              toNat_pos_of_ne_zero hb]
          · subst hb
            have := toNat_pos_of_ne_zero ha
            simp [escape, ha, keyCompare_cons, byteCmp_eq_compare, Nat.compare_eq_ite_lt, this]
          · simp [escape, ha, hb, keyCompare_cons]

theorem stringOfUtf8_utf8Bytes (text : String) : stringOfUtf8 (utf8Bytes text) = some text := by
  have h : (⟨(utf8Bytes text).toArray⟩ : ByteArray) = text.toByteArray := by
    simp [utf8Bytes]
  simp only [stringOfUtf8, h, String.fromUTF8?, String.fromUTF8]
  simp [text.isValidUTF8]

theorem utf8Bytes_of_stringOfUtf8 {bytes : List UInt8} {text : String}
    (h : stringOfUtf8 bytes = some text) : utf8Bytes text = bytes := by
  simp only [stringOfUtf8, String.fromUTF8?] at h
  split at h
  · simp only [Option.some.injEq] at h; subst h; simp [utf8Bytes, String.fromUTF8]
  · simp at h

theorem pow256_pos (width : Nat) : 0 < 256 ^ width := Nat.pow_pos (by decide)

theorem toNat_ofNat_of_lt {n : Nat} (h : n < 256) : (UInt8.ofNat n).toNat = n := by
  simp [Nat.mod_eq_of_lt h]

theorem div_lt256 {value width : Nat} (h : value < 256 ^ (width + 1)) : value / 256 ^ width < 256 := by
  rw [Nat.div_lt_iff_lt_mul (pow256_pos width)]
  rw [Nat.pow_succ] at h; rwa [Nat.mul_comm] at h

theorem length_bigEndian (width value : Nat) : (bigEndian width value).length = width := by
  induction width generalizing value with
  | zero => rfl
  | succ w ih => simp [bigEndian, ih]

theorem readBigEndian_bigEndian (width : Nat) :
    ∀ value rest, value < 256 ^ width →
      readBigEndian width (bigEndian width value ++ rest) = some (value, rest) := by
  induction width with
  | zero => intro value rest h; simp at h; subst h; rfl
  | succ w ih =>
      intro value rest h
      simp only [bigEndian, List.cons_append, readBigEndian]
      rw [ih _ _ (Nat.mod_lt _ (pow256_pos w))]
      simp [toNat_ofNat_of_lt (div_lt256 h), Nat.div_add_mod']

theorem readBigEndian_some (width : Nat) :
    ∀ input value rest, readBigEndian width input = some (value, rest) →
      input = bigEndian width value ++ rest ∧ value < 256 ^ width := by
  induction width with
  | zero =>
      intro input value rest h
      simp [readBigEndian] at h; obtain ⟨rfl, rfl⟩ := h; simp [bigEndian]
  | succ w ih =>
      intro input value rest h
      cases input with
      | nil => simp [readBigEndian] at h
      | cons byte input =>
          simp only [readBigEndian, Option.map_eq_some_iff] at h
          obtain ⟨⟨low, after⟩, hread, heq⟩ := h
          simp only [Prod.mk.injEq] at heq; obtain ⟨rfl, rfl⟩ := heq
          obtain ⟨h1, h2⟩ := ih input low after hread
          have hb : byte.toNat < 256 := byte.toNat_lt
          have hpos := pow256_pos w
          have hdiv : (byte.toNat * 256 ^ w + low) / 256 ^ w = byte.toNat := by
            rw [Nat.add_comm, Nat.add_mul_div_right _ _ hpos, Nat.div_eq_of_lt h2]; simp
          have hmod : (byte.toNat * 256 ^ w + low) % 256 ^ w = low := by
            rw [Nat.add_comm, Nat.add_mul_mod_self_right, Nat.mod_eq_of_lt h2]
          refine ⟨?_, ?_⟩
          · simp [bigEndian, hdiv, hmod, h1]
          · rw [Nat.pow_succ]
            have : byte.toNat * 256 ^ w ≤ 255 * 256 ^ w := Nat.mul_le_mul_right _ (by omega)
            generalize 256 ^ w = M at *
            omega

theorem compare_div_mod (a b M : Nat) (hM : 0 < M) :
    (compare (a / M) (b / M)).then (compare (a % M) (b % M)) = compare a b := by
  have ha := Nat.div_add_mod a M
  have hb := Nat.div_add_mod b M
  have hma := Nat.mod_lt a hM
  have hmb := Nat.mod_lt b hM
  generalize a / M = qa at *
  generalize b / M = qb at *
  generalize a % M = ra at *
  generalize b % M = rb at *
  subst ha; subst hb
  rcases Nat.lt_trichotomy qa qb with h | h | h
  · have hle : M * qa + M ≤ M * qb := by
      rw [← Nat.mul_succ]; exact Nat.mul_le_mul_left M h
    have hlt : M * qa + ra < M * qb + rb := by omega
    rw [(Nat.compare_eq_lt).mpr h, (Nat.compare_eq_lt).mpr hlt]; rfl
  · subst h
    rw [(Nat.compare_eq_eq).mpr rfl, Ordering.eq_then]
    rcases Nat.lt_trichotomy ra rb with h2 | h2 | h2
    · have h3 : M * qa + ra < M * qa + rb := by omega
      rw [(Nat.compare_eq_lt).mpr h2, (Nat.compare_eq_lt).mpr h3]
    · subst h2; rw [(Nat.compare_eq_eq).mpr rfl, (Nat.compare_eq_eq).mpr rfl]
    · have h3 : M * qa + rb < M * qa + ra := by omega
      rw [(Nat.compare_eq_gt).mpr h2, (Nat.compare_eq_gt).mpr h3]
  · have hle : M * qb + M ≤ M * qa := by
      rw [← Nat.mul_succ]; exact Nat.mul_le_mul_left M h
    have hgt : M * qb + rb < M * qa + ra := by omega
    rw [(Nat.compare_eq_gt).mpr h, (Nat.compare_eq_gt).mpr hgt]; rfl

theorem keyCompare_bigEndian (width : Nat) :
    ∀ a b ra rb, a < 256 ^ width → b < 256 ^ width →
      keyCompare (bigEndian width a ++ ra) (bigEndian width b ++ rb)
        = (compare a b).then (keyCompare ra rb) := by
  induction width with
  | zero =>
      intro a b ra rb ha hb
      simp at ha hb; subst ha; subst hb
      simp [bigEndian]
  | succ w ih =>
      intro a b ra rb ha hb
      have hpos := pow256_pos w
      simp only [bigEndian, List.cons_append]
      rw [keyCompare_cons, ih _ _ _ _ (Nat.mod_lt _ hpos) (Nat.mod_lt _ hpos), byteCmp_eq_compare,
        toNat_ofNat_of_lt (div_lt256 ha), toNat_ofNat_of_lt (div_lt256 hb), ← Ordering.then_assoc,
        compare_div_mod a b _ hpos]

theorem byteLength_le_iff (m n : Nat) : byteLength m ≤ n ↔ m < 256 ^ n := by
  induction n generalizing m with
  | zero =>
      rw [byteLength]
      by_cases hm : m = 0 <;> simp [hm]
  | succ k ih =>
      rw [byteLength]
      by_cases hm : m = 0
      · subst hm; simp [pow256_pos]
      · simp only [hm, ite_false]
        rw [Nat.add_le_add_iff_right, ih, Nat.div_lt_iff_lt_mul (by decide), Nat.pow_succ]

theorem lt_pow_byteLength (m : Nat) : m < 256 ^ byteLength m :=
  (byteLength_le_iff m _).mp (Nat.le_refl _)

theorem byteLength_pos {m : Nat} (h : 0 < m) : 0 < byteLength m := by
  rw [byteLength]; simp [Nat.ne_of_gt h]

theorem pow_pred_byteLength_le {m : Nat} (h : 0 < m) : 256 ^ (byteLength m - 1) ≤ m := by
  have hpos := byteLength_pos h
  have := mt (byteLength_le_iff m (byteLength m - 1)).mpr (by omega)
  omega

theorem byteLength_mono {m m' : Nat} (h : m ≤ m') : byteLength m ≤ byteLength m' :=
  (byteLength_le_iff m _).mpr (Nat.lt_of_le_of_lt h (lt_pow_byteLength m'))

theorem byteLength_eq {m n : Nat} (hn : 0 < n) (h1 : 256 ^ (n - 1) ≤ m) (h2 : m < 256 ^ n) :
    byteLength m = n := by
  have hle := (byteLength_le_iff m n).mpr h2
  have hge : ¬ byteLength m ≤ n - 1 := fun h => by
    have := (byteLength_le_iff m (n - 1)).mp h; omega
  omega

theorem byteLength_zero : byteLength 0 = 0 := by rw [byteLength]; simp

theorem then_of_ne_eq {o : Ordering} (h : o ≠ .eq) (p : Ordering) : o.then p = o := by
  cases o <;> first | rfl | exact absurd rfl h

theorem compare_congr {a b c d : Nat} (h1 : a < b ↔ c < d) (h2 : b < a ↔ d < c) :
    compare a b = compare c d := by
  rw [Nat.compare_eq_ite_lt, Nat.compare_eq_ite_lt]; simp only [h1, h2]

theorem pow256_eight : (256 : Nat) ^ 8 = 2 ^ 64 := rfl

theorem integerWidth_le_eight {value : Int} (h : value.natAbs < 2 ^ 64) : integerWidth value ≤ 8 :=
  (byteLength_le_iff _ 8).mpr (by rw [pow256_eight]; exact h)

theorem integerWidth_pos {value : Int} (h : value ≠ 0) : 0 < integerWidth value :=
  byteLength_pos (Int.natAbs_pos.mpr h)

theorem integerCode_of_nonneg {value : Int} (h : 0 ≤ value) :
    integerCode value = 0x14 + integerWidth value := by
  simp [integerCode, Int.not_lt.mpr h]

theorem integerCode_of_neg {value : Int} (h : value < 0) :
    integerCode value = 0x14 - integerWidth value := by
  simp [integerCode, h]

theorem integerPayload_of_nonneg {value : Int} (h : 0 ≤ value) :
    integerPayload value = value.natAbs := by
  simp [integerPayload, Int.not_lt.mpr h]

theorem integerPayload_of_neg {value : Int} (h : value < 0) :
    integerPayload value = 256 ^ integerWidth value - 1 - value.natAbs := by
  simp [integerPayload, h]

theorem natAbs_lt_pow_integerWidth (value : Int) : value.natAbs < 256 ^ integerWidth value :=
  lt_pow_byteLength _

theorem integerPayload_lt (value : Int) : integerPayload value < 256 ^ integerWidth value := by
  have := natAbs_lt_pow_integerWidth value
  have := pow256_pos (integerWidth value)
  unfold integerPayload; split <;> omega

theorem integerCode_range {value : Int} (h : value.natAbs < 2 ^ 64) :
    0x0C ≤ integerCode value ∧ integerCode value ≤ 0x1C := by
  have := integerWidth_le_eight h
  unfold integerCode; split <;> omega

theorem parseInteger_encodeInteger {value : Int} (hvalid : value.natAbs < 2 ^ 64)
    (rest : List UInt8) :
    parseInteger (integerCode value) (bigEndian (integerWidth value) (integerPayload value) ++ rest)
      = some (value, rest) := by
  have hwidth := integerWidth_le_eight hvalid
  have hpayload := integerPayload_lt value
  have hhigh := natAbs_lt_pow_integerWidth value
  have hrange : ¬(integerCode value < TypeFamily.integer.codeRange.1 ∨
      TypeFamily.integer.codeRange.2 < integerCode value) := by
    have := integerCode_range hvalid
    simp only [TypeFamily.codeRange]; omega
  rcases Int.lt_trichotomy value 0 with hneg | hzero | hpos
  · have hm : 0 < value.natAbs := Int.natAbs_pos.mpr (by omega)
    have hw : 0 < integerWidth value := byteLength_pos hm
    have hlow : 256 ^ (integerWidth value - 1) ≤ value.natAbs := pow_pred_byteLength_le hm
    have hcode := integerCode_of_neg hneg
    have hcmp : compare (integerCode value) 0x14 = .lt := Nat.compare_eq_lt.mpr (by omega)
    have hsub : 0x14 - integerCode value = integerWidth value := by omega
    have hpay := integerPayload_of_neg hneg
    rw [parseInteger, ite_eq_right hrange, hcmp]
    simp only [hsub, readBigEndian_bigEndian _ _ _ hpayload, Option.bind_some]
    rw [ite_eq_left (by rw [hpay]; omega), hpay]
    have hback : 256 ^ integerWidth value - 1 - (256 ^ integerWidth value - 1 - value.natAbs)
        = value.natAbs := by omega
    rw [hback]
    simp only [Option.some.injEq, Prod.mk.injEq, and_true, Int.ofNat_eq_natCast]
    omega
  · subst hzero
    have h0 : integerWidth 0 = 0 := byteLength_zero
    have hc0 : integerCode 0 = 0x14 := by simp [integerCode, h0]
    rw [hc0, h0, parseInteger]
    rfl
  · have hm : 0 < value.natAbs := Int.natAbs_pos.mpr (by omega)
    have hw : 0 < integerWidth value := byteLength_pos hm
    have hlow : 256 ^ (integerWidth value - 1) ≤ value.natAbs := pow_pred_byteLength_le hm
    have hcode := integerCode_of_nonneg (Int.le_of_lt hpos)
    have hcmp : compare (integerCode value) 0x14 = .gt := Nat.compare_eq_gt.mpr (by omega)
    have hsub : integerCode value - 0x14 = integerWidth value := by omega
    have hpay := integerPayload_of_nonneg (Int.le_of_lt hpos)
    rw [parseInteger, ite_eq_right hrange, hcmp]
    simp only [hsub, readBigEndian_bigEndian _ _ _ hpayload, Option.bind_some]
    rw [ite_eq_left (by rw [hpay]; omega), hpay]
    simp only [Option.some.injEq, Prod.mk.injEq, and_true, Int.ofNat_eq_natCast]
    omega

theorem parseInteger_some {code : Nat} {input after : List UInt8} {value : Int}
    (h : parseInteger code input = some (value, after)) :
    integerCode value = code ∧
      input = bigEndian (integerWidth value) (integerPayload value) ++ after ∧
      value.natAbs < 2 ^ 64 := by
  unfold parseInteger at h
  split at h
  · simp at h
  rename_i hrange
  have hcode : 0x0C ≤ code ∧ code ≤ 0x1C := by simp only [TypeFamily.codeRange] at hrange; omega
  rcases Nat.lt_trichotomy code 0x14 with hlt | heq | hgt
  · rw [Nat.compare_eq_lt.mpr hlt] at h
    simp only [Option.bind_eq_some_iff] at h
    obtain ⟨⟨complement, rest⟩, hread, hif⟩ := h
    obtain ⟨hinput, hc⟩ := readBigEndian_some _ _ _ _ hread
    split at hif
    · rename_i hcanon
      simp only [Option.some.injEq, Prod.mk.injEq] at hif
      obtain ⟨rfl, rfl⟩ := hif
      generalize hn : 0x14 - code = n at *
      have hn1 : 1 ≤ n := by omega
      have hn8 : n ≤ 8 := by omega
      have hpow : 256 ^ n ≤ 256 ^ 8 := Nat.pow_le_pow_right (by decide) hn8
      have hlo : 256 ^ (n - 1) ≤ 256 ^ n - 1 - complement := by omega
      have hhi : 256 ^ n - 1 - complement < 256 ^ n := by omega
      have hwidth : byteLength (256 ^ n - 1 - complement) = n := byteLength_eq hn1 hlo hhi
      have hpos : 0 < 256 ^ n - 1 - complement := by have := pow256_pos (n - 1); omega
      have hneg : -Int.ofNat (256 ^ n - 1 - complement) < 0 := by simp; omega
      have hnat : (-Int.ofNat (256 ^ n - 1 - complement)).natAbs = 256 ^ n - 1 - complement := by
        simp
      have hw : integerWidth (-Int.ofNat (256 ^ n - 1 - complement)) = n := by
        unfold integerWidth; rw [hnat, hwidth]
      refine ⟨?_, ?_, ?_⟩
      · rw [integerCode_of_neg hneg, hw]; omega
      · rw [integerPayload_of_neg hneg, hw, hnat, hinput]
        congr 2; omega
      · rw [hnat]; rw [pow256_eight] at hpow; omega
    · simp at hif
  · subst heq
    simp only [(Nat.compare_eq_eq).mpr rfl, Option.some.injEq, Prod.mk.injEq] at h
    obtain ⟨rfl, rfl⟩ := h
    have h0 : integerWidth 0 = 0 := byteLength_zero
    refine ⟨by simp [integerCode, h0], by simp [h0, bigEndian], by decide⟩
  · rw [Nat.compare_eq_gt.mpr hgt] at h
    simp only [Option.bind_eq_some_iff] at h
    obtain ⟨⟨magnitude, rest⟩, hread, hif⟩ := h
    obtain ⟨hinput, hm⟩ := readBigEndian_some _ _ _ _ hread
    split at hif
    · rename_i hcanon
      simp only [Option.some.injEq, Prod.mk.injEq] at hif
      obtain ⟨rfl, rfl⟩ := hif
      generalize hn : code - 0x14 = n at *
      have hn1 : 1 ≤ n := by omega
      have hn8 : n ≤ 8 := by omega
      have hpow : 256 ^ n ≤ 256 ^ 8 := Nat.pow_le_pow_right (by decide) hn8
      have hwidth : byteLength magnitude = n := byteLength_eq hn1 hcanon hm
      have hnonneg : (0 : Int) ≤ Int.ofNat magnitude := by simp
      have hnat : (Int.ofNat magnitude).natAbs = magnitude := by simp
      have hw : integerWidth (Int.ofNat magnitude) = n := by
        unfold integerWidth; rw [hnat, hwidth]
      refine ⟨?_, ?_, ?_⟩
      · rw [integerCode_of_nonneg hnonneg, hw]; omega
      · rw [integerPayload_of_nonneg hnonneg, hw, hnat, hinput]
      · rw [hnat]; rw [pow256_eight] at hpow; omega
    · simp at hif

theorem integerWidth_eq_of_code {a b : Int} (ha : a.natAbs < 2 ^ 64) (hb : b.natAbs < 2 ^ 64)
    (h : integerCode a = integerCode b) : integerWidth a = integerWidth b := by
  have := integerWidth_le_eight ha
  have := integerWidth_le_eight hb
  rcases Int.lt_or_le a 0 with ha0 | ha0 <;> rcases Int.lt_or_le b 0 with hb0 | hb0
  · rw [integerCode_of_neg ha0, integerCode_of_neg hb0] at h; omega
  · have := integerWidth_pos (Int.ne_of_lt ha0)
    rw [integerCode_of_neg ha0, integerCode_of_nonneg hb0] at h; omega
  · have := integerWidth_pos (Int.ne_of_lt hb0)
    rw [integerCode_of_nonneg ha0, integerCode_of_neg hb0] at h; omega
  · rw [integerCode_of_nonneg ha0, integerCode_of_nonneg hb0] at h; omega

theorem integer_lex {a b : Int} (ha : a.natAbs < 2 ^ 64) (hb : b.natAbs < 2 ^ 64) (h : a < b) :
    integerCode a < integerCode b ∨
      (integerCode a = integerCode b ∧ integerPayload a < integerPayload b) := by
  have := integerWidth_le_eight ha
  have := integerWidth_le_eight hb
  have hia := natAbs_lt_pow_integerWidth a
  have hib := natAbs_lt_pow_integerWidth b
  rcases Int.lt_or_le a 0 with ha0 | ha0 <;> rcases Int.lt_or_le b 0 with hb0 | hb0
  · have hab : b.natAbs < a.natAbs := by omega
    have hmono : integerWidth b ≤ integerWidth a := byteLength_mono (Nat.le_of_lt hab)
    rw [integerCode_of_neg ha0, integerCode_of_neg hb0, integerPayload_of_neg ha0,
      integerPayload_of_neg hb0]
    by_cases hw : integerWidth a = integerWidth b
    · right; rw [hw] at hia ⊢; exact ⟨rfl, by omega⟩
    · left; omega
  · left
    have := integerWidth_pos (Int.ne_of_lt ha0)
    rw [integerCode_of_neg ha0, integerCode_of_nonneg hb0]; omega
  · omega
  · have hab : a.natAbs < b.natAbs := by omega
    have hmono : integerWidth a ≤ integerWidth b := byteLength_mono (Nat.le_of_lt hab)
    rw [integerCode_of_nonneg ha0, integerCode_of_nonneg hb0, integerPayload_of_nonneg ha0,
      integerPayload_of_nonneg hb0]
    by_cases hw : integerWidth a = integerWidth b
    · right; exact ⟨by rw [hw], hab⟩
    · left; omega

theorem compare_integer {a b : Int} (ha : a.natAbs < 2 ^ 64) (hb : b.natAbs < 2 ^ 64) :
    compare a b = (compare (integerCode a) (integerCode b)).then
      (compare (integerPayload a) (integerPayload b)) := by
  rcases Int.lt_trichotomy a b with h | h | h
  · rw [Int.compare_eq_lt.mpr h]
    rcases integer_lex ha hb h with h1 | ⟨h1, h2⟩
    · rw [Nat.compare_eq_lt.mpr h1]; rfl
    · rw [Nat.compare_eq_eq.mpr h1, Nat.compare_eq_lt.mpr h2]; rfl
  · subst h
    rw [Int.compare_eq_eq.mpr rfl, Nat.compare_eq_eq.mpr rfl, Nat.compare_eq_eq.mpr rfl]; rfl
  · rw [Int.compare_eq_gt.mpr h]
    rcases integer_lex hb ha h with h1 | ⟨h1, h2⟩
    · rw [Nat.compare_eq_gt.mpr h1]; rfl
    · rw [Nat.compare_eq_eq.mpr h1.symm, Nat.compare_eq_gt.mpr h2]; rfl

theorem keyCompare_encodeInteger {a b : Int} (ha : a.natAbs < 2 ^ 64) (hb : b.natAbs < 2 ^ 64)
    (ra rb : List UInt8) :
    keyCompare (encodeInteger a ++ ra) (encodeInteger b ++ rb)
      = (compare a b).then (keyCompare ra rb) := by
  have hca := integerCode_range ha
  have hcb := integerCode_range hb
  simp only [encodeInteger, List.cons_append]
  rw [keyCompare_cons, byteCmp_eq_compare, toNat_ofNat_of_lt (n := integerCode a) (by omega),
    toNat_ofNat_of_lt (n := integerCode b) (by omega), compare_integer ha hb]
  by_cases hc : integerCode a = integerCode b
  · have hw := integerWidth_eq_of_code ha hb hc
    have hpa := integerPayload_lt a
    rw [hw] at hpa ⊢
    rw [keyCompare_bigEndian _ _ _ _ _ hpa (integerPayload_lt b), Ordering.then_assoc]
  · have hne : compare (integerCode a) (integerCode b) ≠ .eq :=
      fun e => hc (Nat.compare_eq_eq.mp e)
    rw [then_of_ne_eq hne, then_of_ne_eq hne, then_of_ne_eq hne]

theorem orderedDouble_lt (bits : UInt64) : orderedDouble bits < 256 ^ 8 := by
  have := bits.toNat_lt
  unfold orderedDouble; rw [pow256_eight]; split <;> omega

theorem doubleOfOrdered_orderedDouble (bits : UInt64) :
    doubleOfOrdered (orderedDouble bits) = bits := by
  have hlt := bits.toNat_lt
  apply UInt64.toNat_inj.mp
  by_cases hb : bits.toNat < 2 ^ 63
  · have h1 : orderedDouble bits = bits.toNat + 2 ^ 63 := by simp [orderedDouble, hb]
    rw [doubleOfOrdered, h1, ite_eq_left (by omega),
      UInt64.toNat_ofNat_of_lt' (by simp only [UInt64.size]; omega)]
    omega
  · have h1 : orderedDouble bits = 2 ^ 64 - 1 - bits.toNat := by simp [orderedDouble, hb]
    rw [doubleOfOrdered, h1, ite_eq_right (by omega),
      UInt64.toNat_ofNat_of_lt' (by simp only [UInt64.size]; omega)]
    omega

theorem orderedDouble_doubleOfOrdered {ordered : Nat} (h : ordered < 256 ^ 8) :
    orderedDouble (doubleOfOrdered ordered) = ordered := by
  rw [pow256_eight] at h
  unfold doubleOfOrdered orderedDouble
  by_cases ho : 2 ^ 63 ≤ ordered
  · rw [ite_eq_left ho, UInt64.toNat_ofNat_of_lt' (by simp only [UInt64.size]; omega), ite_eq_left (by omega)]
    omega
  · rw [ite_eq_right ho, UInt64.toNat_ofNat_of_lt' (by simp only [UInt64.size]; omega), ite_eq_right (by omega)]
    omega

theorem compareDouble_eq (a b : UInt64) :
    compareDouble a b = compare (orderedDouble a) (orderedDouble b) := by
  have ha := a.toNat_lt
  have hb := b.toNat_lt
  unfold compareDouble orderedDouble
  by_cases h1 : a.toNat < 2 ^ 63 <;> by_cases h2 : b.toNat < 2 ^ 63 <;> simp only [h1, h2,
    decide_true, decide_false, ite_true, ite_false]
  · exact compare_congr (by omega) (by omega)
  · exact (Nat.compare_eq_gt.mpr (by omega)).symm
  · exact (Nat.compare_eq_lt.mpr (by omega)).symm
  · exact compare_congr (by omega) (by omega)

theorem familyOfCode_bytes {code : UInt8} (h : familyOfCode code = some .bytes) : code = 0x01 := by
  unfold familyOfCode at h; split at h <;> (try split at h) <;> simp_all

theorem familyOfCode_string {code : UInt8} (h : familyOfCode code = some .string) : code = 0x02 := by
  unfold familyOfCode at h; split at h <;> (try split at h) <;> simp_all

theorem familyOfCode_nested {code : UInt8} (h : familyOfCode code = some .nested) : code = 0x05 := by
  unfold familyOfCode at h; split at h <;> (try split at h) <;> simp_all

theorem familyOfCode_double {code : UInt8} (h : familyOfCode code = some .double) : code = 0x21 := by
  unfold familyOfCode at h; split at h <;> (try split at h) <;> simp_all

theorem familyOfCode_boolean {code : UInt8} (h : familyOfCode code = some .boolean) :
    code = 0x26 ∨ code = 0x27 := by
  unfold familyOfCode at h; split at h <;> (try split at h) <;> simp_all

theorem familyOfCode_integer {code : UInt8} (h : familyOfCode code = some .integer) :
    0x0C ≤ code.toNat ∧ code.toNat ≤ 0x1C := by
  unfold familyOfCode at h; split at h <;> (try split at h) <;> simp_all [TypeFamily.codeRange]

theorem familyOfCode_integerCode {value : Int} (h : value.natAbs < 2 ^ 64) :
    familyOfCode (UInt8.ofNat (integerCode value)) = some .integer := by
  have hrange := integerCode_range h
  have hall : ∀ k < 17, familyOfCode (UInt8.ofNat (0x0C + k)) = some .integer := by decide
  have := hall (integerCode value - 0x0C) (by omega)
  rwa [show 0x0C + (integerCode value - 0x0C) = integerCode value by omega] at this

theorem toNat_integerCode {value : Int} (h : value.natAbs < 2 ^ 64) :
    (UInt8.ofNat (integerCode value)).toNat = integerCode value :=
  toNat_ofNat_of_lt (by have := integerCode_range h; omega)

/-! ## Proofs: round trip -/

theorem valid_cons {element : Element} {rest : List Element} :
    validElements (element :: rest) = true ↔ element.valid = true ∧ validElements rest = true := by
  simp [validElements]

theorem encodeElement_head {element : Element} (h : element.valid) :
    ∃ code rest, encodeElement element = code :: rest ∧ code ≠ 0 ∧ code ≠ 0xFF := by
  cases element with
  | bytes value => exact ⟨0x01, _, rfl, by decide, by decide⟩
  | string value => exact ⟨0x02, _, rfl, by decide, by decide⟩
  | nested elements => exact ⟨0x05, _, rfl, by decide, by decide⟩
  | integer value =>
      have hvalid : value.natAbs < 2 ^ 64 := by simpa [Element.valid] using h
      have hrange := integerCode_range hvalid
      have htoNat := toNat_integerCode hvalid
      refine ⟨UInt8.ofNat (integerCode value), _, rfl, ?_, ?_⟩ <;> intro heq <;>
        rw [heq] at htoNat <;> simp at htoNat <;> omega
  | double bits => exact ⟨0x21, _, rfl, by decide, by decide⟩
  | boolean value => cases value <;> exact ⟨_, [], rfl, by decide, by decide⟩

theorem length_encodeElement_pos {element : Element} (h : element.valid) :
    0 < (encodeElement element).length := by
  obtain ⟨code, rest, henc, -, -⟩ := encodeElement_head h
  simp [henc]

theorem head_pack_append {elements : List Element} (h : validElements elements)
    {rest : List UInt8} (hrest : rest.head? ≠ some 0xFF) :
    (pack elements ++ rest).head? ≠ some 0xFF := by
  cases elements with
  | nil => simpa [pack] using hrest
  | cons element elements =>
      obtain ⟨code, tail, henc, -, hff⟩ := encodeElement_head (valid_cons.mp h).1
      simp [pack, henc, hff]

theorem pack_cons (element : Element) (rest : List Element) :
    pack (element :: rest) = encodeElement element ++ pack rest := rfl

mutual
theorem parseElement_encodeElement : ∀ (element : Element) (fuel : Nat) (rest : List UInt8),
    element.valid → (encodeElement element).length ≤ fuel → rest.head? ≠ some 0xFF →
      parseElement fuel (encodeElement element ++ rest) = some (element, rest)
  | .bytes value, fuel, rest, _, hfuel, hrest => by
      obtain ⟨f, rfl⟩ : ∃ f, fuel = f + 1 := ⟨fuel - 1, by simp [encodeElement] at hfuel; omega⟩
      have hcode : familyOfCode 0x01 = some .bytes := rfl
      simp only [encodeElement, List.cons_append, List.append_assoc, List.nil_append,
        parseElement, hcode, parseElem_escape value rest hrest, Option.map_some]
  | .string value, fuel, rest, _, hfuel, hrest => by
      obtain ⟨f, rfl⟩ : ∃ f, fuel = f + 1 := ⟨fuel - 1, by simp [encodeElement] at hfuel; omega⟩
      have hcode : familyOfCode 0x02 = some .string := rfl
      simp only [encodeElement, List.cons_append, List.append_assoc, List.nil_append,
        parseElement, hcode, parseElem_escape _ rest hrest, Option.bind_some,
        stringOfUtf8_utf8Bytes, Option.map_some]
  | .nested elements, fuel, rest, hvalid, hfuel, hrest => by
      obtain ⟨f, rfl⟩ : ∃ f, fuel = f + 1 := ⟨fuel - 1, by simp [encodeElement] at hfuel; omega⟩
      have hlength : (pack elements).length < f := by simp [encodeElement] at hfuel; omega
      have hcode : familyOfCode 0x05 = some .nested := rfl
      have hvalidElements : validElements elements = true := by simpa [Element.valid] using hvalid
      simp only [encodeElement, List.cons_append, List.append_assoc, List.nil_append,
        parseElement, hcode]
      rw [parseNested_pack elements f rest hvalidElements hlength hrest]
      rfl
  | .integer value, fuel, rest, hvalid, hfuel, _ => by
      obtain ⟨f, rfl⟩ : ∃ f, fuel = f + 1 := ⟨fuel - 1, by simp [encodeElement, encodeInteger] at hfuel; omega⟩
      have hrange : value.natAbs < 2 ^ 64 := by simpa [Element.valid] using hvalid
      simp only [encodeElement, encodeInteger, List.cons_append, parseElement,
        familyOfCode_integerCode hrange, toNat_integerCode hrange,
        parseInteger_encodeInteger hrange rest, Option.map_some]
  | .double bits, fuel, rest, _, hfuel, _ => by
      obtain ⟨f, rfl⟩ : ∃ f, fuel = f + 1 := ⟨fuel - 1, by simp [encodeElement] at hfuel; omega⟩
      have hcode : familyOfCode 0x21 = some .double := rfl
      simp only [encodeElement, List.cons_append, parseElement, hcode,
        readBigEndian_bigEndian 8 _ rest (orderedDouble_lt bits), Option.map_some,
        doubleOfOrdered_orderedDouble]
  | .boolean false, fuel, rest, _, hfuel, _ => by
      obtain ⟨f, rfl⟩ : ∃ f, fuel = f + 1 := ⟨fuel - 1, by simp [encodeElement] at hfuel; omega⟩
      rfl
  | .boolean true, fuel, rest, _, hfuel, _ => by
      obtain ⟨f, rfl⟩ : ∃ f, fuel = f + 1 := ⟨fuel - 1, by simp [encodeElement] at hfuel; omega⟩
      rfl

theorem parseNested_pack : ∀ (elements : List Element) (fuel : Nat) (rest : List UInt8),
    validElements elements → (pack elements).length < fuel → rest.head? ≠ some 0xFF →
      parseNested fuel (pack elements ++ 0 :: rest) = some (elements, rest)
  | [], fuel, rest, _, hfuel, hrest => by
      obtain ⟨f, rfl⟩ : ∃ f, fuel = f + 1 := ⟨fuel - 1, by omega⟩
      cases rest with
      | nil => rfl
      | cons next rest =>
          have hnext : next ≠ 0xFF := fun e => hrest (by simp [e])
          simp [pack, parseNested, hnext]
  | element :: elements, fuel, rest, hvalid, hfuel, hrest => by
      obtain ⟨helement, helements⟩ := valid_cons.mp hvalid
      obtain ⟨code, tail, henc, hzero, -⟩ := encodeElement_head helement
      have hlength := length_encodeElement_pos helement
      obtain ⟨f, rfl⟩ : ∃ f, fuel = f + 1 := ⟨fuel - 1, by omega⟩
      rw [pack_cons] at hfuel ⊢
      simp only [List.length_append] at hfuel
      have hhead : (pack elements ++ 0 :: rest).head? ≠ some 0xFF :=
        head_pack_append helements (by simp)
      have hsplit : encodeElement element ++ pack elements ++ 0 :: rest
          = code :: (tail ++ (pack elements ++ 0 :: rest)) := by simp [henc]
      rw [hsplit]
      simp only [parseNested, hzero, ite_false]
      rw [← List.cons_append, ← henc,
        parseElement_encodeElement element f _ helement (by omega) hhead, Option.bind_some]
      simp only [parseNested_pack elements f rest helements (by omega) hrest, Option.map_some]
end

theorem parseTuple_pack (elements : List Element) (h : validElements elements) :
    ∀ fuel, (pack elements).length < fuel → parseTuple fuel (pack elements) = some elements := by
  induction elements with
  | nil => intro fuel hfuel; obtain ⟨f, rfl⟩ : ∃ f, fuel = f + 1 := ⟨fuel - 1, by omega⟩; rfl
  | cons element elements ih =>
      intro fuel hfuel
      obtain ⟨helement, helements⟩ := valid_cons.mp h
      obtain ⟨code, tail, henc, -, -⟩ := encodeElement_head helement
      have hlength := length_encodeElement_pos helement
      obtain ⟨f, rfl⟩ : ∃ f, fuel = f + 1 := ⟨fuel - 1, by omega⟩
      rw [pack_cons] at hfuel ⊢
      simp only [List.length_append] at hfuel
      have hsplit : encodeElement element ++ pack elements = code :: (tail ++ pack elements) := by
        simp [henc]
      rw [hsplit]
      simp only [parseTuple]
      rw [← List.cons_append, ← henc,
        parseElement_encodeElement element f _ helement (by omega)
          (by simpa using head_pack_append helements (rest := []) (by simp)),
        Option.bind_some]
      simp only [ih helements f (by omega), Option.map_some]

theorem unpack_pack (elements : List Element) (h : validElements elements) :
    unpack (pack elements) = some elements :=
  parseTuple_pack elements h _ (Nat.lt_succ_self _)

/-! ## Proofs: the decoder accepts only the encoder's bytes -/

mutual
theorem parseElement_some : ∀ (fuel : Nat) (input : List UInt8) (element : Element)
    (after : List UInt8), parseElement fuel input = some (element, after) →
      input = encodeElement element ++ after ∧ element.valid = true
  | 0, _, _, _, h => by simp [parseElement] at h
  | _ + 1, [], _, _, h => by simp [parseElement] at h
  | fuel + 1, code :: rest, element, after, h => by
      cases hfamily : familyOfCode code with
      | none => simp [parseElement, hfamily] at h
      | some family =>
        cases family with
        | bytes =>
            have hc := familyOfCode_bytes hfamily; subst hc
            simp only [parseElement, hfamily, Option.map_eq_some_iff] at h
            obtain ⟨⟨value, rest'⟩, hparse, heq⟩ := h
            simp only [Prod.mk.injEq] at heq; obtain ⟨rfl, rfl⟩ := heq
            obtain ⟨hrest, -⟩ := parseElem_some _ _ _ hparse
            exact ⟨by simp [encodeElement, hrest], rfl⟩
        | string =>
            have hc := familyOfCode_string hfamily; subst hc
            simp only [parseElement, hfamily, Option.bind_eq_some_iff, Option.map_eq_some_iff] at h
            obtain ⟨⟨value, rest'⟩, hparse, text, htext, heq⟩ := h
            simp only [Prod.mk.injEq] at heq; obtain ⟨rfl, rfl⟩ := heq
            obtain ⟨hrest, -⟩ := parseElem_some _ _ _ hparse
            exact ⟨by simp [encodeElement, hrest, utf8Bytes_of_stringOfUtf8 htext], rfl⟩
        | nested =>
            have hc := familyOfCode_nested hfamily; subst hc
            simp only [parseElement, hfamily, Option.map_eq_some_iff] at h
            obtain ⟨⟨elements, rest'⟩, hparse, heq⟩ := h
            simp only [Prod.mk.injEq] at heq; obtain ⟨rfl, rfl⟩ := heq
            obtain ⟨hrest, hvalid⟩ := parseNested_some fuel rest elements rest' hparse
            exact ⟨by simp [encodeElement, hrest], by simpa [Element.valid] using hvalid⟩
        | integer =>
            simp only [parseElement, hfamily, Option.map_eq_some_iff] at h
            obtain ⟨⟨value, rest'⟩, hparse, heq⟩ := h
            simp only [Prod.mk.injEq] at heq; obtain ⟨rfl, rfl⟩ := heq
            obtain ⟨hcode, hrest, hvalid⟩ := parseInteger_some hparse
            have hbyte : UInt8.ofNat (integerCode value) = code := by
              rw [hcode]; exact UInt8.ofNat_toNat
            exact ⟨by simp [encodeElement, encodeInteger, hbyte, hrest],
              by simpa [Element.valid] using hvalid⟩
        | double =>
            have hc := familyOfCode_double hfamily; subst hc
            simp only [parseElement, hfamily, Option.map_eq_some_iff] at h
            obtain ⟨⟨ordered, rest'⟩, hparse, heq⟩ := h
            simp only [Prod.mk.injEq] at heq; obtain ⟨rfl, rfl⟩ := heq
            obtain ⟨hrest, hlt⟩ := readBigEndian_some _ _ _ _ hparse
            exact ⟨by simp [encodeElement, orderedDouble_doubleOfOrdered hlt, hrest], rfl⟩
        | boolean =>
            simp only [parseElement, hfamily, Option.some.injEq, Prod.mk.injEq] at h
            obtain ⟨rfl, rfl⟩ := h
            rcases familyOfCode_boolean hfamily with hc | hc <;> subst hc <;>
              exact ⟨rfl, rfl⟩

theorem parseNested_some : ∀ (fuel : Nat) (input : List UInt8) (elements : List Element)
    (after : List UInt8), parseNested fuel input = some (elements, after) →
      input = pack elements ++ 0 :: after ∧ validElements elements = true
  | 0, _, _, _, h => by simp [parseNested] at h
  | _ + 1, [], _, _, h => by simp [parseNested] at h
  | fuel + 1, byte :: rest, elements, after, h => by
      by_cases hbyte : byte = 0
      · subst hbyte
        cases rest with
        | nil =>
            simp [parseNested] at h; obtain ⟨rfl, rfl⟩ := h
            exact ⟨rfl, rfl⟩
        | cons next rest =>
            by_cases hnext : next = 0xFF
            · simp [parseNested, hnext] at h
            · simp [parseNested, hnext] at h; obtain ⟨rfl, rfl⟩ := h
              exact ⟨rfl, rfl⟩
      · simp only [parseNested, hbyte, ite_false, Option.bind_eq_some_iff,
          Option.map_eq_some_iff] at h
        obtain ⟨⟨element, rest'⟩, helement, ⟨elements', after'⟩, hnested, heq⟩ := h
        simp only [Prod.mk.injEq] at heq; obtain ⟨rfl, rfl⟩ := heq
        obtain ⟨h1, h2⟩ := parseElement_some fuel (byte :: rest) element rest' helement
        obtain ⟨h3, h4⟩ := parseNested_some fuel rest' elements' after' hnested
        exact ⟨by rw [h1, h3, pack_cons]; simp, by simp [validElements, h2, h4]⟩
end

theorem parseTuple_some : ∀ (fuel : Nat) (input : List UInt8) (elements : List Element),
    parseTuple fuel input = some elements → input = pack elements ∧ validElements elements = true
  | 0, _, _, h => by simp [parseTuple] at h
  | _ + 1, [], _, h => by simp [parseTuple] at h; subst h; exact ⟨rfl, rfl⟩
  | fuel + 1, byte :: rest, elements, h => by
      simp only [parseTuple, Option.bind_eq_some_iff, Option.map_eq_some_iff] at h
      obtain ⟨⟨element, rest'⟩, helement, elements', htuple, rfl⟩ := h
      obtain ⟨h1, h2⟩ := parseElement_some fuel (byte :: rest) element rest' helement
      obtain ⟨h3, h4⟩ := parseTuple_some fuel rest' elements' htuple
      exact ⟨by rw [h1, h3, pack_cons], by simp [validElements, h2, h4]⟩

/-- The decoder accepts exactly the encoder's image, so every stored key has one spelling. -/
theorem pack_unpack {key : Key} {elements : List Element} (h : unpack key = some elements) :
    pack elements = key ∧ validElements elements = true := by
  obtain ⟨h1, h2⟩ := parseTuple_some _ _ _ h
  exact ⟨h1.symm, h2⟩

theorem pack_injective {left right : List Element} (hleft : validElements left)
    (hright : validElements right) (h : pack left = pack right) : left = right := by
  have := unpack_pack left hleft
  rw [h, unpack_pack right hright] at this
  exact (Option.some.inj this).symm

/-- The edge has one spelling: ±(2^64 − 1) are in the store and pack to the eight-byte forms Java, Go
    and Ruby write; the arbitrary-precision forms decode neither as a tuple nor as an integer; ±2^64
    are outside. -/
theorem integer_edge :
    (Element.integer 18446744073709551615).valid ∧ (Element.integer (-18446744073709551615)).valid ∧
      pack [.integer 18446744073709551615] = 0x1C :: List.replicate 8 0xFF ∧
      pack [.integer (-18446744073709551615)] = 0x0C :: List.replicate 8 0x00 ∧
      unpack (0x1D :: 0x08 :: List.replicate 8 0xFF) = none ∧
      unpack (0x0B :: 0xF7 :: List.replicate 8 0x00) = none ∧
      parseInteger 0x1D (0x08 :: List.replicate 8 0xFF) = none ∧
      parseInteger 0x0B (0xF7 :: List.replicate 8 0x00) = none ∧
      (Element.integer 18446744073709551616).valid = false ∧
      (Element.integer (-18446744073709551616)).valid = false :=
  have maximum : unpack (0x1C :: List.replicate 8 0xFF) = some [.integer 18446744073709551615] := rfl
  have minimum : unpack (0x0C :: List.replicate 8 0x00) = some [.integer (-18446744073709551615)] :=
    rfl
  ⟨by decide, by decide, (pack_unpack maximum).1, (pack_unpack minimum).1, rfl, rfl, rfl, rfl,
    by decide, by decide⟩

/-! ## Proofs: byte order is FDB's tuple order -/

theorem familyOfCode_mem {code : UInt8} {family : TypeFamily} (h : familyOfCode code = some family) :
    family.codeRange.1 ≤ code.toNat ∧ code.toNat ≤ family.codeRange.2 := by
  cases family
  case integer => exact familyOfCode_integer h
  case boolean => rcases familyOfCode_boolean h with h | h <;> subst h <;> decide
  case bytes => have := familyOfCode_bytes h; subst this; decide
  case string => have := familyOfCode_string h; subst this; decide
  case nested => have := familyOfCode_nested h; subst this; decide
  case double => have := familyOfCode_double h; subst this; decide

theorem TypeFamily.code_injective {f g : TypeFamily} (h : f.code = g.code) : f = g := by
  cases f <;> cases g <;> simp_all [TypeFamily.code]

theorem compare_code_of_family_ne {c d : UInt8} {f g : TypeFamily} (hc : familyOfCode c = some f)
    (hd : familyOfCode d = some g) (hfg : f ≠ g) :
    compare c.toNat d.toNat = compare f.code g.code := by
  have hcm := familyOfCode_mem hc
  have hdm := familyOfCode_mem hd
  apply compare_congr <;> cases f <;> cases g <;>
    simp only [TypeFamily.codeRange, TypeFamily.code] at hcm hdm ⊢ <;>
    first | exact absurd rfl hfg | omega

theorem encodeElement_family {element : Element} (h : element.valid) :
    ∃ code rest, encodeElement element = code :: rest ∧ familyOfCode code = some element.family := by
  cases element
  case integer value =>
    exact ⟨_, _, rfl, familyOfCode_integerCode (by simpa [Element.valid] using h)⟩
  case boolean value => cases value <;> exact ⟨_, _, rfl, rfl⟩
  all_goals exact ⟨_, _, rfl, rfl⟩

theorem compareElement_of_family_ne {a b : Element} (h : a.family ≠ b.family) :
    compareElement a b = compare a.family.code b.family.code := by
  cases a <;> cases b <;> first | rfl | exact absurd rfl h

theorem keyCompare_encodeElement_mixed {a b : Element} (ha : a.valid) (hb : b.valid)
    (hfamily : a.family ≠ b.family) (ra rb : List UInt8) :
    keyCompare (encodeElement a ++ ra) (encodeElement b ++ rb)
      = (compareElement a b).then (keyCompare ra rb) := by
  obtain ⟨codeA, tailA, hencA, hfamilyA⟩ := encodeElement_family ha
  obtain ⟨codeB, tailB, hencB, hfamilyB⟩ := encodeElement_family hb
  have hne : compare a.family.code b.family.code ≠ .eq :=
    fun h => hfamily (TypeFamily.code_injective (Nat.compare_eq_eq.mp h))
  rw [hencA, hencB, List.cons_append, List.cons_append, keyCompare_cons, byteCmp_eq_compare,
    compare_code_of_family_ne hfamilyA hfamilyB hfamily, compareElement_of_family_ne hfamily,
    then_of_ne_eq hne, then_of_ne_eq hne]

mutual
theorem keyCompare_encodeElement : ∀ (left right : Element) (leftRest rightRest : List UInt8),
    left.valid → right.valid → leftRest.head? ≠ some 0xFF → rightRest.head? ≠ some 0xFF →
      keyCompare (encodeElement left ++ leftRest) (encodeElement right ++ rightRest)
        = (compareElement left right).then (keyCompare leftRest rightRest)
  | .bytes x, b, ra, rb, ha, hb, hra, hrb => by
      cases b
      case bytes y =>
        simp only [encodeElement, List.cons_append, List.append_assoc, List.nil_append]
        rw [keyCompare_cons, byteCmp_self, Ordering.eq_then, keyCompare_escape x y ra rb hra hrb]
        rfl
      all_goals exact keyCompare_encodeElement_mixed ha hb (by simp [Element.family]) ra rb
  | .string x, b, ra, rb, ha, hb, hra, hrb => by
      cases b
      case string y =>
        simp only [encodeElement, List.cons_append, List.append_assoc, List.nil_append]
        rw [keyCompare_cons, byteCmp_self, Ordering.eq_then, keyCompare_escape _ _ ra rb hra hrb]
        rfl
      all_goals exact keyCompare_encodeElement_mixed ha hb (by simp [Element.family]) ra rb
  | .nested xs, b, ra, rb, ha, hb, hra, hrb => by
      cases b
      case nested ys =>
        have hxs : validElements xs = true := by simpa [Element.valid] using ha
        have hys : validElements ys = true := by simpa [Element.valid] using hb
        simp only [encodeElement, List.cons_append, List.append_assoc, List.nil_append]
        rw [keyCompare_cons, byteCmp_self, Ordering.eq_then,
          keyCompare_packNested xs ys ra rb hxs hys hra hrb]
        rfl
      all_goals exact keyCompare_encodeElement_mixed ha hb (by simp [Element.family]) ra rb
  | .integer x, b, ra, rb, ha, hb, _, _ => by
      cases b
      case integer y =>
        have hx : x.natAbs < 2 ^ 64 := by simpa [Element.valid] using ha
        have hy : y.natAbs < 2 ^ 64 := by simpa [Element.valid] using hb
        exact keyCompare_encodeInteger hx hy ra rb
      all_goals exact keyCompare_encodeElement_mixed ha hb (by simp [Element.family]) ra rb
  | .double x, b, ra, rb, ha, hb, _, _ => by
      cases b
      case double y =>
        simp only [encodeElement, List.cons_append]
        rw [keyCompare_cons, byteCmp_self, Ordering.eq_then,
          keyCompare_bigEndian 8 _ _ ra rb (orderedDouble_lt x) (orderedDouble_lt y),
          ← compareDouble_eq]
        rfl
      all_goals exact keyCompare_encodeElement_mixed ha hb (by simp [Element.family]) ra rb
  | .boolean x, b, ra, rb, ha, hb, _, _ => by
      cases b
      case boolean y =>
        cases x <;> cases y <;>
          simp [encodeElement, keyCompare_cons, byteCmp_eq_compare, compareElement, compareBoolean] <;>
          rfl
      all_goals exact keyCompare_encodeElement_mixed ha hb (by simp [Element.family]) ra rb

theorem keyCompare_packNested : ∀ (left right : List Element) (leftRest rightRest : List UInt8),
    validElements left → validElements right → leftRest.head? ≠ some 0xFF →
      rightRest.head? ≠ some 0xFF →
      keyCompare (pack left ++ 0 :: leftRest) (pack right ++ 0 :: rightRest)
        = (compareElements left right).then (keyCompare leftRest rightRest)
  | [], [], ra, rb, _, _, _, _ => by
      simp only [pack, List.nil_append]
      rw [keyCompare_cons, byteCmp_self]
      rfl
  | [], b :: bs, ra, rb, _, hb, _, _ => by
      obtain ⟨code, tail, henc, hzero, -⟩ := encodeElement_head (valid_cons.mp hb).1
      rw [pack_cons, henc]
      simp only [pack, List.nil_append, List.cons_append]
      rw [keyCompare_cons, byteCmp_eq_compare,
        Nat.compare_eq_lt.mpr (by simpa using toNat_pos_of_ne_zero hzero)]
      rfl
  | a :: as, [], ra, rb, ha, _, _, _ => by
      obtain ⟨code, tail, henc, hzero, -⟩ := encodeElement_head (valid_cons.mp ha).1
      rw [pack_cons, henc]
      simp only [pack, List.nil_append, List.cons_append]
      rw [keyCompare_cons, byteCmp_eq_compare,
        Nat.compare_eq_gt.mpr (by simpa using toNat_pos_of_ne_zero hzero)]
      rfl
  | a :: as, b :: bs, ra, rb, ha, hb, hra, hrb => by
      obtain ⟨ha1, ha2⟩ := valid_cons.mp ha
      obtain ⟨hb1, hb2⟩ := valid_cons.mp hb
      rw [pack_cons, pack_cons, List.append_assoc, List.append_assoc,
        keyCompare_encodeElement a b _ _ ha1 hb1 (head_pack_append ha2 (by simp))
          (head_pack_append hb2 (by simp)),
        keyCompare_packNested as bs ra rb ha2 hb2 hra hrb, ← Ordering.then_assoc]
      rfl
end

theorem compare_pack : ∀ (left right : List Element), validElements left → validElements right →
    keyCompare (pack left) (pack right) = compareElements left right
  | [], [], _, _ => rfl
  | [], b :: bs, _, hb => by
      obtain ⟨code, tail, henc, -, -⟩ := encodeElement_head (valid_cons.mp hb).1
      rw [pack_cons, henc]; rfl
  | a :: as, [], ha, _ => by
      obtain ⟨code, tail, henc, -, -⟩ := encodeElement_head (valid_cons.mp ha).1
      rw [pack_cons, henc]; rfl
  | a :: as, b :: bs, ha, hb => by
      obtain ⟨ha1, ha2⟩ := valid_cons.mp ha
      obtain ⟨hb1, hb2⟩ := valid_cons.mp hb
      rw [pack_cons, pack_cons,
        keyCompare_encodeElement a b _ _ ha1 hb1
          (by simpa using head_pack_append ha2 (rest := []) (by simp))
          (by simpa using head_pack_append hb2 (rest := []) (by simp)),
        compare_pack as bs ha2 hb2]
      rfl

/-- Evaluator terms are packed elements, so term equality and order are byte comparisons. -/
theorem term_bytes {left right : Element} (hleft : left.valid) (hright : right.valid) :
    (pack [left] = pack [right] ↔ left = right) ∧
      keyCompare (pack [left]) (pack [right]) = compareElement left right := by
  have hl : validElements [left] := by simp [validElements, hleft]
  have hr : validElements [right] := by simp [validElements, hright]
  refine ⟨⟨fun h => ?_, fun h => by rw [h]⟩, ?_⟩
  · simpa using pack_injective hl hr h
  · rw [compare_pack _ _ hl hr]
    simp only [compareElements]
    cases h : compareElement left right <;> rfl

/-! ## Proofs: a subspace is a range -/

theorem valid_append {a b : List Element} :
    validElements (a ++ b) = true ↔ validElements a = true ∧ validElements b = true := by
  induction a with
  | nil => simp [validElements]
  | cons element a ih => simp [validElements, ih, and_assoc]

theorem pack_append (a b : List Element) : pack (a ++ b) = pack a ++ pack b := by
  induction a with
  | nil => rfl
  | cons element a ih => rw [List.cons_append, pack_cons, pack_cons, ih, List.append_assoc]

theorem encodeElement_unique {left right : Element} {leftRest rightRest : List UInt8}
    (hleft : left.valid) (hright : right.valid) (hleftRest : leftRest.head? ≠ some 0xFF)
    (hrightRest : rightRest.head? ≠ some 0xFF)
    (h : encodeElement left ++ leftRest = encodeElement right ++ rightRest) :
    left = right ∧ leftRest = rightRest := by
  have h1 := parseElement_encodeElement left
    ((encodeElement left).length + (encodeElement right).length) leftRest hleft (by omega) hleftRest
  have h2 := parseElement_encodeElement right
    ((encodeElement left).length + (encodeElement right).length) rightRest hright (by omega)
    hrightRest
  rw [h] at h1
  have := h1.symm.trans h2
  simp only [Option.some.injEq, Prod.mk.injEq] at this
  exact this

theorem between_prefix : ∀ (pre key : List UInt8), keyCompare pre key ≠ .gt →
    keyCompare key (pre ++ [0xFF]) = .lt → ∃ suffix, key = pre ++ suffix ∧ suffix.head? ≠ some 0xFF
  | [], key, _, hlt => by
      refine ⟨key, rfl, ?_⟩
      cases key with
      | nil => simp
      | cons c rest =>
          intro hc
          simp only [List.head?_cons, Option.some.injEq] at hc
          subst hc
          rw [List.nil_append, keyCompare_cons, byteCmp_self, Ordering.eq_then] at hlt
          cases rest <;> simp_all
  | c :: pre, [], hle, _ => absurd rfl hle
  | c :: pre, d :: key, hle, hlt => by
      rw [keyCompare_cons] at hle
      rw [List.cons_append, keyCompare_cons] at hlt
      rcases Nat.lt_trichotomy c.toNat d.toNat with h | h | h
      · rw [byteCmp_eq_compare, Nat.compare_eq_gt.mpr h, Ordering.gt_then] at hlt
        cases hlt
      · have hcd : c = d := UInt8.toNat_inj.mp h
        subst hcd
        rw [byteCmp_self, Ordering.eq_then] at hle hlt
        obtain ⟨suffix, h1, h2⟩ := between_prefix pre key hle hlt
        exact ⟨suffix, by rw [h1]; rfl, h2⟩
      · rw [byteCmp_eq_compare, Nat.compare_eq_gt.mpr h, Ordering.gt_then] at hle
        exact absurd rfl hle

theorem prefix_of_pack_eq : ∀ (pre key : List Element) (suffix : List UInt8),
    validElements pre → validElements key → suffix.head? ≠ some 0xFF →
      pack key = pack pre ++ suffix → pre <+: key
  | [], key, _, _, _, _, _ => List.nil_prefix
  | element :: pre, [], suffix, hpre, _, _, h => by
      have := length_encodeElement_pos (valid_cons.mp hpre).1
      have hlength := congrArg List.length h
      have hnil : pack ([] : List Element) = [] := rfl
      simp [pack_cons, hnil] at hlength
      omega
  | element :: pre, other :: key, suffix, hpre, hkey, hsuffix, h => by
      obtain ⟨hp1, hp2⟩ := valid_cons.mp hpre
      obtain ⟨hk1, hk2⟩ := valid_cons.mp hkey
      rw [pack_cons, pack_cons, List.append_assoc] at h
      obtain ⟨rfl, hrest⟩ := encodeElement_unique hk1 hp1
        (by simpa using head_pack_append hk2 (rest := []) (by simp))
        (head_pack_append hp2 hsuffix) h
      obtain ⟨tail, htail⟩ := prefix_of_pack_eq pre key suffix hp2 hk2 hsuffix hrest
      exact ⟨tail, by rw [List.cons_append, htail]⟩

/-- A subspace is a range: the keys in `[pack prefixTuple, pack prefixTuple ++ [0xFF])` are exactly
    the tuples that extend `prefixTuple`. FDB's `Subspace.range()` starts at `pack prefixTuple ++
    [0x00]` and so leaves out the key `pack prefixTuple` itself. -/
theorem subspace_range {prefixTuple tuple : List Element} (hprefix : validElements prefixTuple)
    (htuple : validElements tuple) :
    (keyLe (pack prefixTuple) (pack tuple) = true ∧
        keyLt (pack tuple) (pack prefixTuple ++ [0xFF]) = true) ↔ prefixTuple <+: tuple := by
  constructor
  · rintro ⟨hle, hlt⟩
    have hle' : keyCompare (pack prefixTuple) (pack tuple) ≠ .gt := by
      intro h; simp [Hidama.Storage.keyLe, h] at hle
    have hlt' : keyCompare (pack tuple) (pack prefixTuple ++ [0xFF]) = .lt := by
      unfold Hidama.Storage.keyLt at hlt; split at hlt <;> simp_all
    obtain ⟨suffix, hsplit, hhead⟩ := between_prefix _ _ hle' hlt'
    exact prefix_of_pack_eq prefixTuple tuple suffix hprefix htuple hhead hsplit
  · rintro ⟨suffix, rfl⟩
    have hs : validElements suffix = true := (valid_append.mp htuple).2
    have hhead : (pack suffix).head? ≠ some 0xFF := by
      simpa using head_pack_append hs (rest := []) (by simp)
    rw [pack_append]
    constructor
    · have h := keyCompare_append_left (pack prefixTuple) [] (pack suffix)
      rw [List.append_nil] at h
      unfold Hidama.Storage.keyLe
      rw [h]
      cases pack suffix <;> rfl
    · unfold Hidama.Storage.keyLt
      rw [keyCompare_append_left, keyCompare_lt_of_head _ _ hhead]

/-- Byte-prefix-freedom fails for byte strings and strings: `(b"a",)` and `("a",)` pack to byte
    prefixes of `(b"a\x00",)` and `("a\x00",)`. `subspace_range` holds regardless, because the range
    ends at `0xFF` and no type code is `0xFF`. -/
theorem bytes_and_strings_not_prefix_free :
    pack [.bytes [0x61]] <+: pack [.bytes [0x61, 0x00]] ∧ [0x61] ≠ ([0x61, 0x00] : List UInt8) ∧
      pack [.string "a"] <+: pack [.string "a\x00"] ∧ "a" ≠ "a\x00" :=
  ⟨⟨[0xFF, 0x00], by decide⟩, by decide, ⟨[0xFF, 0x00], by decide⟩, by decide⟩

theorem encodeElement_injective {left right : Element} (hleft : left.valid) (hright : right.valid)
    (h : encodeElement left = encodeElement right) : left = right :=
  (encodeElement_unique (leftRest := []) (rightRest := []) hleft hright (by simp) (by simp)
    (by simpa using h)).1

theorem encodeElement_prefix_free {left right : Element} (hleft : left.valid) (hright : right.valid)
    (hfamily : left.family ≠ .bytes ∧ left.family ≠ .string)
    (hprefix : encodeElement left <+: encodeElement right) : left = right := by
  obtain ⟨codeLeft, tailLeft, hencLeft, hfamilyLeft⟩ := encodeElement_family hleft
  obtain ⟨codeRight, tailRight, hencRight, hfamilyRight⟩ := encodeElement_family hright
  obtain ⟨rest, hrest⟩ := hprefix
  have hcode : codeLeft = codeRight := by
    rw [hencLeft, hencRight] at hrest; simp only [List.cons_append, List.cons.injEq] at hrest
    exact hrest.1
  subst hcode
  have hsame : left.family = right.family := Option.some.inj (hfamilyLeft.symm.trans hfamilyRight)
  have hequal : ∀ {width : Nat}, (encodeElement left).length = width →
      (encodeElement right).length = width → left = right := fun h1 h2 =>
    encodeElement_injective hleft hright
      (List.IsPrefix.eq_of_length ⟨rest, hrest⟩ (h1.trans h2.symm))
  cases left <;> cases right <;> simp [Element.family] at hfamily hsame
  case integer.integer value other =>
    have hvalue : value.natAbs < 2 ^ 64 := by simpa [Element.valid] using hleft
    have hother : other.natAbs < 2 ^ 64 := by simpa [Element.valid] using hright
    have hcodes : integerCode value = integerCode other := by
      have := congrArg UInt8.toNat (show UInt8.ofNat (integerCode value) = UInt8.ofNat (integerCode other) by
        simp only [encodeElement, encodeInteger, List.cons.injEq] at hencLeft hencRight
        exact hencLeft.1.trans hencRight.1.symm)
      rwa [toNat_integerCode hvalue, toNat_integerCode hother] at this
    exact hequal (width := 1 + integerWidth value)
      (by simp [encodeElement, encodeInteger, length_bigEndian]; omega)
      (by simp [encodeElement, encodeInteger, length_bigEndian,
        integerWidth_eq_of_code hvalue hother hcodes]; omega)
  case double.double =>
    exact hequal (width := 9) (by simp [encodeElement, length_bigEndian])
      (by simp [encodeElement, length_bigEndian])
  case boolean.boolean value other =>
    exact hequal (width := 1) (by cases value <;> rfl) (by cases other <;> rfl)
  case nested.nested elements others =>
    have helements : validElements elements = true := by simpa [Element.valid] using hleft
    have hothers : validElements others = true := by simpa [Element.valid] using hright
    simp only [encodeElement, List.cons_append, List.cons.injEq, true_and, List.append_assoc] at hrest
    rcases List.eq_nil_or_concat rest with hnil | ⟨middle, last, hlast⟩
    · subst hnil
      simp only [List.append_nil] at hrest
      rw [pack_injective helements hothers (List.append_inj' hrest rfl).1]
    · subst hlast
      have hsplit : pack others = pack elements ++ 0 :: middle := by
        have := List.append_inj' (s₁ := pack elements ++ 0 :: middle) (t₁ := [last])
          (s₂ := pack others) (t₂ := [0]) (by simpa using hrest) rfl
        exact this.1.symm
      obtain ⟨tail, htail⟩ := prefix_of_pack_eq elements others (0 :: middle) helements hothers
        (by simp) hsplit
      subst htail
      rw [pack_append] at hsplit
      have hzero := List.append_cancel_left hsplit
      cases tail with
      | nil => simp [pack] at hzero
      | cons first tail =>
          obtain ⟨code, tailBytes, henc, hnonzero, -⟩ :=
            encodeElement_head (valid_cons.mp (valid_append.mp hothers).2).1
          rw [pack_cons, henc] at hzero
          simp only [List.cons_append, List.cons.injEq] at hzero
          exact absurd hzero.1 hnonzero

/-! ## Proofs: the tuple of byte strings -/

theorem valid_bytes (t : Tuple) : validElements (t.map Element.bytes) = true := by
  induction t with
  | nil => rfl
  | cons e t ih => simp [validElements, Element.valid, ih]

theorem encode_eq_pack (t : Tuple) : encode t = pack (t.map Element.bytes) := by
  induction t with
  | nil => rfl
  | cons e t ih => rw [encode, List.map_cons, pack_cons, ih]; rfl

theorem length_le_encode (t : Tuple) : t.length ≤ (encode t).length := by
  induction t with
  | nil => simp [encode]
  | cons e t ih => simp [encode, encElem, encodeElement]; omega

theorem parseElement_bytes (fuel : Nat) (value rest : List UInt8) (hrest : rest.head? ≠ some 0xFF) :
    parseElement (fuel + 1) (encElem value ++ rest) = some (.bytes value, rest) := by
  have hcode : familyOfCode 0x01 = some .bytes := rfl
  simp only [encElem, encodeElement, List.cons_append, List.append_assoc, List.nil_append,
    parseElement, hcode, parseElem_escape value rest hrest, Option.map_some]

theorem parseTuple_encode (t : Tuple) :
    ∀ n, t.length < n → parseTuple n (encode t) = some (t.map Element.bytes) := by
  induction t with
  | nil => intro n hn; obtain ⟨f, rfl⟩ : ∃ f, n = f + 1 := ⟨n - 1, by omega⟩; rfl
  | cons e t ih =>
      intro n hn
      simp only [List.length_cons] at hn
      obtain ⟨f, rfl⟩ : ∃ f, n = f + 2 := ⟨n - 2, by omega⟩
      have hhead : (encode t).head? ≠ some 0xFF := by
        rw [encode_eq_pack]; simpa using head_pack_append (valid_bytes t) (rest := []) (by simp)
      have hsplit : encode (e :: t) = 0x01 :: (escape e ++ 0 :: encode t) := by
        simp [encode, encElem, encodeElement]
      rw [hsplit]
      simp only [parseTuple]
      rw [show (0x01 : UInt8) :: (escape e ++ 0 :: encode t) = encElem e ++ encode t by
        simp [encElem, encodeElement], parseElement_bytes f e _ hhead, Option.bind_some]
      simp only [ih (f + 1) (by omega), Option.map_some, List.map_cons]

theorem mapM_asBytes (t : Tuple) : (t.map Element.bytes).mapM Element.asBytes = some t := by
  induction t with
  | nil => rfl
  | cons e t ih => simp [List.mapM_cons, Element.asBytes, ih]

theorem decodeFuel_encode (t : Tuple) :
    ∀ n, t.length < n → decodeFuel n (encode t) = some t := by
  intro n hn
  rw [decodeFuel, parseTuple_encode t n hn, Option.bind_some, mapM_asBytes]

theorem decode_encode (t : Tuple) : decode (encode t) = some t :=
  decodeFuel_encode t _ (by have := length_le_encode t; omega)

theorem lexLt_eq (a b : List UInt8) : lexLt a b = (keyCompare a b == .lt) := by
  induction a generalizing b with
  | nil => cases b <;> rfl
  | cons x xs ih =>
      cases b with
      | nil => rfl
      | cons y ys =>
          rw [lexLt, keyCompare_cons, ih, Hidama.Storage.byteCmp]
          by_cases h1 : x.toNat < y.toNat
          · simp [h1]
          · by_cases h2 : y.toNat < x.toNat <;> simp [h1, h2]

theorem tupleLt_eq (a b : Tuple) :
    tupleLt a b = (compareElements (a.map Element.bytes) (b.map Element.bytes) == .lt) := by
  induction a generalizing b with
  | nil => cases b <;> rfl
  | cons x xs ih =>
      cases b with
      | nil => rfl
      | cons y ys =>
          simp only [tupleLt, List.map_cons, compareElements, compareElement, lexLt_eq, ih]
          rw [keyCompare_swap x y]
          cases keyCompare x y <;> simp [Ordering.swap]

theorem lexLt_encode (a b : Tuple) : lexLt (encode a) (encode b) = tupleLt a b := by
  rw [lexLt_eq, tupleLt_eq, encode_eq_pack, encode_eq_pack,
    compare_pack _ _ (valid_bytes a) (valid_bytes b)]

example : tupleLt [[0x41]] [[0x41, 0x00]] = true := by decide
example : lexLt (encode [[0x41]]) (encode [[0x41, 0x00]]) = true := by decide
example : tupleLt [[0x41]] [[0x42]] = true := by decide
example : lexLt (encode [[0x41]]) (encode [[0x42]]) = true := by decide

end Hidama.TupleCodec
