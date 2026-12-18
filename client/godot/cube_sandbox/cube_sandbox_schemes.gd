# SPDX-License-Identifier: MIT
# Copyright (c) 2026 K. S. Ernest (iFire) Lee
extends RefCounted
## The three Chibifire colour schemes the cube sandbox page drew with (tokens.css, generated from
## contract-design-chibifire's tokens), the 12 cube colours (--part-mask-01..12) and the 9 holder colours
## (--measure-*), as the page had them before the web client was removed (hidama-cube-sandbox 90ca1f0^).

const DEFAULT := "observatory"
const ORDER := ["paper-and-ink", "observatory", "blueprint"]
const LABELS := {"paper-and-ink": "Paper", "observatory": "Observatory", "blueprint": "Blueprint"}

const SCHEMES := {
	"paper-and-ink": {
		"paper": Color("#eeeeeb"),
		"paper_2": Color("#e4e4e0"),
		"rule": Color("#c8c8c2"),
		"good": Color("#0b7970"),
		"bad": Color("#ac4c4e"),
		"lit": Color("#2878d9"),
		"lit_hi": Color("#2878d9"),
		"card": Color("#fbfbf9"),
		"ink": Color("#222222"),
		"mute": Color("#6b6b6b"),
		"kicker": Color("#6b6b6b"),
		"heading": Color("#222222"),
		"button": Color("#222222"),
		"button_text": Color("#eeeeeb"),
	},
	"observatory": {
		"paper": Color("#0b1026"),
		"paper_2": Color("#121a3a"),
		"rule": Color8(239, 230, 210, 41),
		"good": Color("#5fc2b6"),
		"bad": Color("#e07a7a"),
		"lit": Color("#c9a14a"),
		"lit_hi": Color("#e7c878"),
		"card": Color8(18, 26, 58, 217),
		"ink": Color("#efe6d2"),
		"mute": Color8(239, 230, 210, 158),
		"kicker": Color("#c9a14a"),
		"heading": Color("#e7c878"),
		"button": Color("#c9a14a"),
		"button_text": Color("#0b1026"),
	},
	"blueprint": {
		"paper": Color("#17365d"),
		"paper_2": Color("#1c4170"),
		"rule": Color8(238, 244, 251, 76),
		"good": Color("#a8e6cf"),
		"bad": Color("#ffb3ab"),
		"lit": Color("#eef4fb"),
		"lit_hi": Color("#f9fcff"),
		"card": Color("#17365d"),
		"ink": Color("#eef4fb"),
		"mute": Color8(238, 244, 251, 184),
		"kicker": Color("#eef4fb"),
		"heading": Color("#eef4fb"),
		"button": Color("#eef4fb"),
		"button_text": Color("#17365d"),
	},
}

## Each island its own colours: cube gid - 1 + 5 * (the island's index among those drawn).
const CUBE_COLORS := [Color("#dd817a"), Color("#d58a55"), Color("#bf9840"), Color("#9ca74d"), Color("#6fb171"), Color("#3ab59a"), Color("#1db2c0"), Color("#4ba9db"), Color("#7b9de6"), Color("#a48fde"), Color("#c385c6"), Color("#d67fa2")]

## A holder's colour: its player id modulo 9 (net/holder-mark.mjs holderColorToken).
const HOLDER_COLORS := [Color("#bc6a78"), Color("#b8724a"), Color("#9f8331"), Color("#71934c"), Color("#339a7c"), Color("#0f97a9"), Color("#528ac3"), Color("#857bc1"), Color("#aa6ea4")]
