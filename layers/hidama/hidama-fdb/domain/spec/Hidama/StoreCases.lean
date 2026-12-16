import Hidama.Tuple
import Hidama.EntityPacket
/-!
# hidama — the codec cases of the relational store v1 format

One list of cases for the gate (`lake exe store-vectors`), which checks them against known bytes, and
for the corpus (`lake exe store-corpus`), which carries the spec's answers for them to every codec.
-/
namespace Hidama.StoreCases

open Hidama.TupleCodec

structure Encoding where
  name : String
  tuple : List Element
  bytes : List UInt8

def encodings : List Encoding := [
  ⟨"tuple.md byte string", [.bytes [0x66, 0x6F, 0x6F, 0x00, 0x62, 0x61, 0x72]],
    [0x01, 0x66, 0x6F, 0x6F, 0x00, 0xFF, 0x62, 0x61, 0x72, 0x00]⟩,
  ⟨"tuple.md unicode string", [.string "F\xd4O\x00bar"],
    [0x02, 0x46, 0xC3, 0x94, 0x4F, 0x00, 0xFF, 0x62, 0x61, 0x72, 0x00]⟩,
  ⟨"tuple.md nested tuple, without its null",
    [.nested [.bytes [0x66, 0x6F, 0x6F, 0x00, 0x62, 0x61, 0x72], .nested []]],
    [0x05, 0x01, 0x66, 0x6F, 0x6F, 0x00, 0xFF, 0x62, 0x61, 0x72, 0x00, 0x05, 0x00, 0x00]⟩,
  ⟨"tuple.md integer", [.integer (-5551212)], [0x11, 0xAB, 0x4B, 0x93]⟩,
  ⟨"('foo', 1)", [.string "foo", .integer 1], [0x02, 0x66, 0x6F, 0x6F, 0x00, 0x15, 0x01]⟩,
  ⟨"empty tuple", [], []⟩,
  ⟨"empty byte string", [.bytes []], [0x01, 0x00]⟩,
  ⟨"empty string", [.string ""], [0x02, 0x00]⟩,
  ⟨"empty nested tuple", [.nested []], [0x05, 0x00]⟩,
  ⟨"byte string of zeros", [.bytes [0x00, 0x00]], [0x01, 0x00, 0xFF, 0x00, 0xFF, 0x00]⟩,
  ⟨"byte string with 0xFF", [.bytes [0xFF, 0x00, 0xFF]], [0x01, 0xFF, 0x00, 0xFF, 0xFF, 0x00]⟩,
  ⟨"string beyond the BMP", [.string (String.singleton (Char.ofNat 0x10348))],
    [0x02, 0xF0, 0x90, 0x8D, 0x88, 0x00]⟩,
  ⟨"U+0080, the first two-byte scalar", [.string (String.singleton (Char.ofNat 0x80))], [0x02, 0xC2, 0x80, 0x00]⟩,
  ⟨"U+07FF", [.string (String.singleton (Char.ofNat 0x7FF))], [0x02, 0xDF, 0xBF, 0x00]⟩,
  ⟨"U+0800", [.string (String.singleton (Char.ofNat 0x800))], [0x02, 0xE0, 0xA0, 0x80, 0x00]⟩,
  ⟨"U+D7FF, below the surrogates", [.string (String.singleton (Char.ofNat 0xD7FF))],
    [0x02, 0xED, 0x9F, 0xBF, 0x00]⟩,
  ⟨"U+E000, above the surrogates", [.string (String.singleton (Char.ofNat 0xE000))],
    [0x02, 0xEE, 0x80, 0x80, 0x00]⟩,
  ⟨"U+10FFFF, the last scalar", [.string (String.singleton (Char.ofNat 0x10FFFF))],
    [0x02, 0xF4, 0x8F, 0xBF, 0xBF, 0x00]⟩,
  ⟨"nested in nested", [.nested [.nested [.integer 1, .string "a"], .bytes [0x78]]],
    [0x05, 0x05, 0x15, 0x01, 0x02, 0x61, 0x00, 0x00, 0x01, 0x78, 0x00, 0x00]⟩,
  ⟨"zero", [.integer 0], [0x14]⟩,
  ⟨"one", [.integer 1], [0x15, 0x01]⟩,
  ⟨"minus one", [.integer (-1)], [0x13, 0xFE]⟩,
  ⟨"255", [.integer 255], [0x15, 0xFF]⟩,
  ⟨"256", [.integer 256], [0x16, 0x01, 0x00]⟩,
  ⟨"-255", [.integer (-255)], [0x13, 0x00]⟩,
  ⟨"-256", [.integer (-256)], [0x12, 0xFE, 0xFF]⟩,
  ⟨"2^32 - 1", [.integer 4294967295], [0x18, 0xFF, 0xFF, 0xFF, 0xFF]⟩,
  ⟨"2^32", [.integer 4294967296], [0x19, 0x01, 0x00, 0x00, 0x00, 0x00]⟩,
  ⟨"i64 max", [.integer 9223372036854775807],
    [0x1C, 0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]⟩,
  ⟨"i64 min", [.integer (-9223372036854775808)],
    [0x0C, 0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]⟩,
  ⟨"2^63", [.integer 9223372036854775808], [0x1C, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]⟩,
  ⟨"u64 max - 1", [.integer 18446744073709551614],
    [0x1C, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFE]⟩,
  ⟨"u64 max, as Java, Go and Ruby write it", [.integer 18446744073709551615],
    [0x1C, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]⟩,
  ⟨"minus (u64 max - 1)", [.integer (-18446744073709551614)],
    [0x0C, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01]⟩,
  ⟨"minus u64 max, as Java, Go and Ruby write it", [.integer (-18446744073709551615)],
    [0x0C, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]⟩,
  ⟨"double 0.0", [.double 0x0000000000000000], [0x21, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]⟩,
  ⟨"double -0.0", [.double 0x8000000000000000], [0x21, 0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]⟩,
  ⟨"double 1.0", [.double 0x3FF0000000000000], [0x21, 0xBF, 0xF0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]⟩,
  ⟨"double -1.0", [.double 0xBFF0000000000000], [0x21, 0x40, 0x0F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]⟩,
  ⟨"double +inf", [.double 0x7FF0000000000000], [0x21, 0xFF, 0xF0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]⟩,
  ⟨"double -inf", [.double 0xFFF0000000000000], [0x21, 0x00, 0x0F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]⟩,
  ⟨"double NaN", [.double 0x7FF8000000000000], [0x21, 0xFF, 0xF8, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]⟩,
  ⟨"double -NaN", [.double 0xFFF8000000000000], [0x21, 0x00, 0x07, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]⟩,
  ⟨"double smallest subnormal", [.double 0x0000000000000001],
    [0x21, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01]⟩,
  ⟨"false", [.boolean false], [0x26]⟩,
  ⟨"true", [.boolean true], [0x27]⟩,
  ⟨"space, relation, key columns", [.integer 0, .integer 7, .integer 42, .bytes [0x00, 0x01]],
    [0x14, 0x15, 0x07, 0x15, 0x2A, 0x01, 0x00, 0xFF, 0x01, 0x00]⟩
]

def fdbOrder : List (List Element) := [
  [.bytes []], [.bytes [], .integer 0], [.bytes [0x00]], [.bytes [0x00, 0x00]], [.bytes [0x00, 0xFF]],
  [.bytes [0x01]], [.bytes [0xFF]],
  [.string ""], [.string "a"], [.string "a", .bytes []], [.string "a\x00"], [.string "b"],
  [.string "\xd4"], [.string (String.singleton (Char.ofNat 0x10348))],
  [.nested []], [.nested [.bytes []]], [.nested [.bytes [0x00]]], [.nested [.integer 0]],
  [.nested [.integer 0], .bytes []], [.nested [.integer 0, .integer 0]], [.nested [.integer 1]],
  [.integer (-18446744073709551615)], [.integer (-9223372036854775808)], [.integer (-256)],
  [.integer (-255)], [.integer (-1)], [.integer 0], [.integer 0, .bytes []], [.integer 1],
  [.integer 255], [.integer 256], [.integer 9223372036854775807], [.integer 9223372036854775808],
  [.integer 18446744073709551615],
  [.double 0xFFF8000000000000], [.double 0xFFF0000000000000], [.double 0xBFF0000000000000],
  [.double 0x8000000000000001], [.double 0x8000000000000000], [.double 0x0000000000000000],
  [.double 0x0000000000000001], [.double 0x3FF0000000000000], [.double 0x7FF0000000000000],
  [.double 0x7FF8000000000000],
  [.boolean false], [.boolean true]
]

structure Rejected where
  name : String
  bytes : List UInt8

/-- ±(2^64 − 1) in the arbitrary-precision codes, which `design/tuple.md` reserves for magnitudes of 9
    to 255 bytes. Neither the tuple decoder nor the integer decoder may take them. -/
def arbitraryPrecisionEdgeSpellings : List Rejected := [
  ⟨"u64 max in the arbitrary-precision code 0x1D",
    [0x1D, 0x08, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]⟩,
  ⟨"minus u64 max in the arbitrary-precision code 0x0B",
    [0x0B, 0xF7, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]⟩
]

/-- Where a key would carry them: in a nested tuple, and after space 0 and relation 7. -/
def arbitraryPrecisionEdgeInContext : List Rejected :=
  arbitraryPrecisionEdgeSpellings.flatMap fun case => [
    ⟨case.name ++ ", inside a nested tuple", 0x05 :: case.bytes ++ [0x00]⟩,
    ⟨case.name ++ ", as a key column", [0x14, 0x15, 0x07] ++ case.bytes⟩ ]

def rejected : List Rejected := [
  ⟨"planted: raw bytes typed 0x02, not UTF-8", [0x02, 0xC3, 0x28, 0x00]⟩,
  ⟨"planted: raw bytes typed 0x02, high bytes", [0x02, 0xFF, 0xFE, 0x00]⟩,
  ⟨"string with an overlong NUL (Java's modified UTF-8)", [0x02, 0xC0, 0x80, 0x00]⟩,
  ⟨"string with an overlong three-byte slash", [0x02, 0xE0, 0x80, 0xAF, 0x00]⟩,
  ⟨"string with a surrogate", [0x02, 0xED, 0xA0, 0x80, 0x00]⟩,
  ⟨"string above U+10FFFF", [0x02, 0xF4, 0x90, 0x80, 0x80, 0x00]⟩,
  ⟨"string with a truncated scalar", [0x02, 0xE2, 0x82, 0x00]⟩,
  ⟨"string with a lone continuation byte", [0x02, 0x80, 0x00]⟩,
  ⟨"null (no NULLs in the store)", [0x00]⟩,
  ⟨"null inside a nested tuple", [0x05, 0x00, 0xFF, 0x00]⟩,
  ⟨"tuple.md nested test case, with its null",
    [0x05, 0x01, 0x66, 0x6F, 0x6F, 0x00, 0xFF, 0x62, 0x61, 0x72, 0x00, 0x00, 0xFF, 0x05, 0x00, 0x00]⟩
] ++ arbitraryPrecisionEdgeSpellings ++ arbitraryPrecisionEdgeInContext ++ [
  ⟨"zero in one byte (not minimal)", [0x15, 0x00]⟩,
  ⟨"one in two bytes (not minimal)", [0x16, 0x00, 0x01]⟩,
  ⟨"negative zero in one byte (not minimal)", [0x13, 0xFF]⟩,
  ⟨"truncated integer", [0x1C, 0xFF]⟩,
  ⟨"truncated double", [0x21, 0x00, 0x00]⟩,
  ⟨"unterminated byte string", [0x01, 0x66, 0x6F, 0x6F]⟩,
  ⟨"escaped zero, then no terminator", [0x01, 0x61, 0x00, 0xFF]⟩,
  ⟨"unterminated nested tuple", [0x05, 0x01, 0x61, 0x00]⟩,
  ⟨"float32 (tuple.md -42f, not in the store's set)", [0x20, 0x3D, 0xD7, 0xFF, 0xFF]⟩,
  ⟨"UUID (not in the store's set)",
    [0x30, 0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F]⟩,
  ⟨"96-bit versionstamp (not in the store's set)",
    [0x33, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x02, 0x00, 0x03]⟩,
  ⟨"deprecated nested tuple 0x03", [0x03, 0x04]⟩,
  ⟨"escape byte as a type code", [0xFF]⟩
]

/-- Integers on both sides of every width boundary below eight bytes: the corpus takes their bytes
    from the spec, and the gate checks they round-trip. -/
def integerWidthCases : List (List Element) :=
  (List.range 7).flatMap fun width =>
    let boundary : Int := 256 ^ (width + 1)
    [[.integer (boundary - 1)], [.integer boundary], [.integer (1 - boundary)], [.integer (-boundary)]]

structure Refused where
  name : String
  tuple : List Element

def refused : List Refused := [
  ⟨"2^64: outside the store", [.integer 18446744073709551616]⟩,
  ⟨"minus 2^64: outside the store", [.integer (-18446744073709551616)]⟩,
  ⟨"2^64 inside a nested tuple", [.nested [.integer 18446744073709551616]]⟩
]

def hexOf (bytes : List UInt8) : String := EntityPacket.hex bytes.toArray

-- The element syntax of the corpora: b:<hex>, s:<hex>, i:<decimal>, d:<hex>, false, true, (…).
mutual
def elementText : Element → String
  | .bytes value => "b:" ++ hexOf value
  | .string value => "s:" ++ hexOf (utf8Bytes value)
  | .nested elements => "(" ++ elementsText elements ++ ")"
  | .integer value => "i:" ++ toString value
  | .double bits => "d:" ++ hexOf (bigEndian 8 bits.toNat)
  | .boolean value => toString value

def elementsText : List Element → String
  | [] => ""
  | [element] => elementText element
  | element :: rest => elementText element ++ " " ++ elementsText rest
end

def tupleText (tuple : List Element) : String := "(" ++ elementsText tuple ++ ")"

end Hidama.StoreCases
