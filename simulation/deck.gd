extends RefCounted

## Decks contain stable catalogue codes only. Prices, stock and opening
## positions always come from the match fixture.
const LIMIT := 6
const DRAW := 2

static func starter(roster: Array) -> Array:
	# New catalogue entries are available without changing either starter.
	var cards := catalogue(roster)
	cards.erase("HAT")
	cards.erase("IFV")
	cards.erase("SPG")
	return cards

static func catalogue(roster: Array) -> Array:
	return roster.map(func(spec: Dictionary) -> String: return spec.code)

static func error(roster: Array,cards: Array) -> String:
	if cards.size()>LIMIT:
		return "Choose at most six cards."
	var pool := catalogue(roster)
	for code: Variant in cards:
		if not code is String or code not in pool:
			return "Unit unavailable in this match."
	return "" if "CMD" in cards else "Add a command card to play."

static func valid_pair(roster: Array,picks: Array) -> bool:
	return picks.size()==2 and picks[0] is Array and picks[1] is Array \
		and error(roster,picks[0]).is_empty() and error(roster,picks[1]).is_empty()

static func unarmed(cards: Array) -> bool:
	return not cards.is_empty() and cards.count("CMD")==cards.size()

static func opening_cost(roster: Array,cards: Array) -> int:
	var cost := 0
	for spec: Dictionary in roster:
		if spec.code in cards and not spec.get("reserve_only",false):
			cost += int(spec.price)
	return cost

static func warning(cards: Array) -> String:
	if unarmed(cards):
		return "No armed units"
	if "IFV" in cards and not cards.any(func(c: String) -> bool: return c in ["SCT","HAT","INF","ATGM"]):
		return "No infantry to transport"
	if "SCT" not in cards and "REC" not in cards:
		return "No reconnaissance"
	if "MBT" not in cards and "ATGM" not in cards and "INF" not in cards and "HAT" not in cards and "SPG" not in cards:
		return "No anti-armor weapons"
	return ""
