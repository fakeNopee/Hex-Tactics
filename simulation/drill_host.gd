extends RefCounted

## Host-only authority for the fully visible connection drill.
## The transport must derive seat from the connection, never the payload.
const MatchState := preload("res://simulation/match.gd")
const FIELDS := {
	"move":["id","path","reverse"], "face":["id","facing"],
	"swap":["id","ally"], "end":[]
}
var _state: MatchState
var _last_request: Array[int] = [0,0]

static func settings() -> Dictionary:
	var fixture: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://data/drill.json"))
	fixture.roster = fixture.roster.filter(func(spec: Dictionary) -> bool:
		return spec.code in ["MBT","INF","CMD"])
	return fixture

func _init() -> void:
	_state = MatchState.new(settings())

## Request IDs increase per seat. Only accepted commands consume an ID.
func submit(seat: int, request: Dictionary) -> String:
	if seat != 0 and seat != 1:
		return "Invalid seat"
	if not request.get("request_id") is int or not request.get("kind") is String:
		return "Invalid request"
	if request.request_id <= _last_request[seat]:
		return "Duplicate request"
	if not FIELDS.has(request.kind):
		return "Unknown order"
	var fields: Array = FIELDS[request.kind]
	if request.size() != fields.size()+3 or not request.has("revision") or not request.has_all(fields):
		return "Invalid request"
	if request.kind == "move":
		# Every legal drill step costs at least one MP.
		if not request.path is Array or request.path.size() > _max_steps():
			return "Invalid route"
	var command := request.duplicate()
	command.team = seat
	var error := _state.submit(command)
	if error.is_empty():
		_last_request[seat] = request.request_id
	return error

func _max_steps() -> int:
	var limit := 0
	for spec: Dictionary in _state.config.roster:
		limit = maxi(limit,int(spec.mp))
	return limit

## Explicit field lists keep future simulation data private by default.
func _change_for(seat: int, id: int, source: Dictionary) -> Dictionary:
	var change := {"id":id, "pos":source.pos, "facing":source.facing}
	if _state.units[id].team == seat:
		change.left = source.left
	return change

## Return a fresh snapshot and events after the recipient's last complete revision.
## Use zero for the complete permitted action log.
func view_for(seat: int, after_revision: int = 0) -> Dictionary:
	if seat != 0 and seat != 1:
		return {}
	if after_revision < 0 or after_revision > _state.revision:
		return {}
	var units: Array[Dictionary] = []
	for id in range(_state.units.size()):
		var u := _state.units[id]
		var item := _change_for(seat,id,u)
		item.team = u.team
		item.code = u.code
		units.append(item)
	var events: Array[Dictionary] = []
	for event in _state.events:
		if event.revision <= after_revision:
			continue
		var changes: Array[Dictionary] = []
		for change: Dictionary in event.changes:
			changes.append(_change_for(seat,change.id,change))
		events.append({"revision":event.revision, "rules":event.rules, "kind":event.kind,
			"turn":event.turn, "team":event.team, "changes":changes})
	return {"revision":_state.revision, "rules":MatchState.RULES_REVISION,
		"team":_state.team, "turn":_state.turn, "active":_state.active,
		"last_request":_last_request[seat], "units":units, "events":events}
