extends RefCounted

## Decks contain stable catalogue codes only. Prices, stock and opening
## positions always come from the match fixture.
const LIMIT := 6
const DRAW := 2

static func starter(roster: Array) -> Array:
	return roster.map(func(spec: Dictionary) -> String: return spec.code)

static func error(roster: Array,cards: Array) -> String:
	if cards.size()>LIMIT:
		return "Choose at most six cards."
	var pool := starter(roster)
	for code: Variant in cards:
		if not code is String or code not in pool:
			return "Unit unavailable in this match."
		if code!="CMD" and cards.count(code)>1:
			return "Only command cards can repeat."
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
	if "SCT" not in cards and "REC" not in cards:
		return "No reconnaissance"
	if "MBT" not in cards and "ATGM" not in cards and "INF" not in cards:
		return "No anti-armor weapons"
	return ""
