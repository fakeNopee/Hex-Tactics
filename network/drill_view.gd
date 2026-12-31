extends "res://simulation/match.gd"

## Only static definitions and the local seat's permitted results feed previews.
const Host := preload("res://simulation/drill_host.gd")
var seat: int
var last_request := 0

func _init(player: int) -> void:
	super(Host.settings(), false)
	seat = player
	revision = -1

func can_act(id: int) -> bool:
	return team == seat and super.can_act(id)

func submit(_command: Dictionary) -> String:
	return "Waiting for host approval"

func _valid_piece(item: Variant, snapshot: bool) -> bool:
	if not item is Dictionary or not item.get("id") is int:
		return false
	var count: int = config.roster.size()
	var id: int = item.id
	if id < 0 or id >= count*2:
		return false
	var owner := 0 if id < count else 1
	var spec: Dictionary = config.roster[id%count]
	if snapshot and (not item.get("team") is int or item.team != owner or not item.get("code") is String or item.code != spec.code):
		return false
	if not item.get("pos") is Vector2i or not cells.has(item.pos):
		return false
	if not item.get("facing") is int or item.facing < 0 or item.facing > 5:
		return false
	if owner == seat and (not item.get("left") is int or item.left < 0 or item.left > spec.mp):
		return false
	return item.size() == 3 + int(owner == seat) + 2*int(snapshot)

func _valid_event(event: Variant, view: Dictionary) -> bool:
	if not event is Dictionary or event.size() != 6 or not event.get("changes") is Array:
		return false
	for key: String in ["revision","turn","team","rules"]:
		if not event.get(key) is int or event[key] != view[key]:
			return false
	if not event.get("kind") is String:
		return false
	var sizes := {"step":1,"turned":1,"swapped":2,"turn_started":config.roster.size()}
	if event.changes.size() != sizes.get(event.kind,-1):
		return false
	for change: Variant in event.changes:
		if not _valid_piece(change,false):
			return false
	return true

## A revision describes one action. Its final changes must agree with the
## filtered board, including private balances only where this seat sees them.
func _consistent_result(view: Dictionary) -> bool:
	if view.revision == 0:
		return view.turn == 1 and view.team == 0 and view.active == -1
	var kind: String = view.events[0].kind
	var passed := kind == "turn_started"
	if view.turn != turn+int(passed) or view.team != (1-team if passed else team):
		return false
	if passed:
		if view.active != -1:
			return false
	elif view.active < 0 or (active >= 0 and view.active != active):
		return false
	if view.events.size() > 1 and kind != "step":
		return false
	var final := {}
	for event: Dictionary in view.events:
		if event.kind != kind or (not passed and event.changes[0].id != view.active):
			return false
		for change: Dictionary in event.changes:
			if view.units[change.id].team != view.team or (kind != "step" and final.has(change.id)):
				return false
			final[change.id] = change
	for item: Dictionary in view.units:
		var expected: Dictionary = final.get(item.id,units[item.id])
		if item.pos != expected.pos or item.facing != expected.facing or item.get("left") != expected.get("left"):
			return false
	return true

## Require revision zero first, then one complete result per reliable packet.
## Validate into temporary collections before replacing the current board.
func apply_snapshot(view: Dictionary, expected_request: int) -> bool:
	if view.size() != 8 or not view.get("units") is Array or not view.get("events") is Array:
		return false
	for key: String in ["revision","rules","turn","team","active","last_request"]:
		if not view.get(key) is int:
			return false
	if view.revision != revision+1 or view.rules != RULES_REVISION or view.last_request != expected_request:
		return false
	if view.team not in [0,1] or view.turn < 1 or view.active < -1:
		return false
	if view.units.size() != 2*config.roster.size() or view.events.is_empty() != (view.revision == 0):
		return false
	var pieces: Array[Dictionary] = []
	var positions := {}
	for item: Variant in view.units:
		if not _valid_piece(item,true) or item.id != pieces.size() or positions.has(item.pos):
			return false
		var piece: Dictionary = config.roster[item.id%config.roster.size()].duplicate(true)
		piece.merge(item,true)
		pieces.append(piece)
		positions[item.pos] = item.id
	if view.active >= pieces.size() or (view.active >= 0 and pieces[view.active].team != view.team):
		return false
	for event: Variant in view.events:
		if not _valid_event(event,view):
			return false
	if not _consistent_result(view):
		return false
	units = pieces
	occupied = positions
	revision = view.revision
	team = view.team
	turn = view.turn
	active = view.active
	last_request = expected_request
	events.append_array(view.events)
	return true
