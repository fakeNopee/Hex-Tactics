extends RefCounted

## Host-only authority for the selected connection drill.
## The transport must derive seat from the connection, never the payload.
const MatchState := preload("res://simulation/match.gd")
const Fog := preload("res://simulation/fog_drill.gd")
const Battle := preload("res://simulation/tank_battle.gd")
const FIELDS := {
	"shell":["id","dest"], "board":["id","dest"], "unload":["id","dest"], "exit":["id","dest"],
	"move":["id","path","reverse"], "face":["id","facing"],
	"purchase":["index","spawn"],"swap":["id","ally"], "recover":["id"], "end":[], "attack":Battle.VEHICLE_FIELDS
}
var _state: Battle
var _fog: Fog
var _max_steps := 0
var _last_request: Array[int] = [0,0]

static func settings(with_fog: bool = false,crossings: bool = false,preset: Dictionary = {}) -> Dictionary:
	var fixture := MatchState.fixture(crossings) if preset.is_empty() else preset.duplicate(true)
	if with_fog:
		return fixture
	fixture.roster = fixture.roster.filter(func(spec: Dictionary) -> bool:
		return spec.code!="REC")
	return fixture

func _init(with_fog: bool = false,crossings: bool = false,picks: Array = [],armies: Array = [],first: int = 0,selected: Dictionary = {}) -> void:
	var fixture := settings(with_fog,crossings) if selected.is_empty() else selected.duplicate(true)
	if with_fog:
		_fog = Fog.new(fixture,true,picks,armies,first)
	else:
		_state = Battle.new(fixture,true,picks,armies,first)
	for spec: Dictionary in fixture.roster:
		_max_steps = maxi(_max_steps,int(spec.mp))

func battle() -> Battle:
	return (_fog._state as Battle) if _fog else _state

func quiet_for(seat: int) -> bool:
	return _fog!=null and _fog.quiet_for(seat)

func conclude(reason: MatchState.End) -> void:
	if _fog:
		_fog.conclude(reason)
	else:
		_state.conclude(reason)

## Request IDs increase per seat. Only accepted commands consume an ID.
func submit(seat: int, request: Dictionary) -> String:
	if seat != 0 and seat != 1:
		return "Invalid seat"
	if not request.get("request_id") is int or not request.get("kind") is String:
		return "Invalid request"
	if request.request_id <= _last_request[seat]:
		return "Duplicate request"
	if request.request_id != _last_request[seat]+1:
		return "Invalid request"
	if not FIELDS.has(request.kind):
		return "Unknown order"
	var fields: Array = FIELDS[request.kind]
	if request.kind=="purchase" and request.has("cargo"):
		fields = ["index","spawn","cargo"]
	elif request.kind=="attack" and request.has("suppressed"):
		fields = Battle.SCOUT_FIELDS
	elif request.kind=="attack" and not request.has("ammo"):
		fields = Battle.ATGM_FIELDS if request.has("missile") else Battle.SQUAD_FIELDS
	if request.size() != fields.size()+3 or not request.has("revision") or not request.has_all(fields):
		return "Invalid request"
	if request.kind == "move":
		# Every legal drill step costs at least one MP.
		if not request.path is Array or request.path.size() > _max_steps:
			return "Invalid route"
	var command := request.duplicate()
	command.erase("request_id")
	command.team = seat
	var error := _fog.submit(command) if _fog else _state.submit(command)
	if error.is_empty():
		_last_request[seat] = request.request_id
	return error

## Explicit field lists keep future simulation data private by default.
func _change_for(seat: int, id: int, source: Dictionary) -> Dictionary:
	var change := {"id":id, "pos":source.pos, "facing":source.facing}
	if _state.units[id].team == seat:
		change.left = source.left
	return change

## Return a fresh snapshot and events after the recipient's last complete revision.
## Fog sends only the latest observation batch, once per recipient revision.
func view_for(seat: int, after_revision: int = 0) -> Dictionary:
	if seat != 0 and seat != 1:
		return {}
	if _fog:
		var snapshot := _fog.snapshot(seat)
		if after_revision<0 or after_revision>snapshot.revision:
			return {}
		snapshot.last_request = _last_request[seat]
		return snapshot
	if after_revision < 0 or after_revision > _state.revision:
		return {}
	var units: Array[Dictionary] = []
	for id in range(_state.units.size()):
		var u := _state.units[id]
		var item := _change_for(seat,id,u) if u.has("pos") else {"id":id}
		item.team = u.team
		item.code = u.code
		if u.has("hp"):
			item.hp = int(u.hp)
		if u.has("aboard"):
			item.aboard = u.aboard
		if (u.has("pos") or u.has("aboard")) and u.team==seat and u.has("primary_ready"):
			item.primary_ready = u.primary_ready
		units.append(item)
	var events: Array[Dictionary] = []
	for event in _state.events:
		if event.revision <= after_revision:
			continue
		if event.kind=="shell":
			events.append(Battle.Shell.report(event))
			continue
		if event.kind in MatchState.TRANSPORT:
			events.append(event.duplicate())
			continue
		if event.kind=="attack":
			var impact := Battle.impact_report(event)
			impact.merge({"revision":event.revision,"rules":event.rules,"team":event.team})
			events.append(impact)
			continue
		# A shot or transfer and its turn refresh share one result. Refresh is implicit
		# in the new team, turn and owner balances on that result.
		if event.kind=="turn_started" and (_state.orders[event.revision-1].kind in ["attack","shell"] or _state.orders[event.revision-1].kind in MatchState.TRANSPORT):
			continue
		var changes: Array[Dictionary] = []
		for change: Dictionary in event.changes:
			changes.append(_change_for(seat,change.id,change))
		events.append({"revision":event.revision, "rules":event.rules, "kind":event.kind,
			"turn":event.turn, "team":event.team, "changes":changes})
	var result := {"revision":_state.revision, "rules":_state.rules_revision(),"winner":_state.winner,
		"team":_state.team, "turn":_state.turn, "active":_state.active,
		"last_request":_last_request[seat], "units":units, "events":events}
	if _state.territory:
		result.economy = _state.territory.summary(_state.units,_state.turn,seat)
		if _state.winner>=0:
			result.decks = _state.reserves.decks.duplicate(true)
	return result
