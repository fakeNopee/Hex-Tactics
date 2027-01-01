extends "res://simulation/balance.gd"

## One sandbox's agreed baseline, applied values and public audit. Drafts
## and file names live in the UI only. Rewinding a TEST appends to history.
var current: PackedInt32Array
var history: Array[Dictionary] = []
var revision := 0
var author := -1
var offered := PackedInt32Array()
var offer_id := -1

func _init(settings: Dictionary) -> void:
	super(settings)
	current = values.duplicate()

func editable(i: int) -> bool:
	var field := _fields[i]
	# The sandbox clock is off. Changing maximum HP requires a migration
	# policy for wounded pieces. The editor already sets individual HP.
	return not field.label.begins_with("terrain.clock.") and not (field.path.has("roster") and field.key=="hp")

func allowed(candidate: PackedInt32Array) -> bool:
	if not valid(candidate):
		return false
	for i in values.size():
		if not editable(i) and candidate[i]!=values[i]:
			return false
	return true

func fields() -> Array[Dictionary]:
	return _fields

func _display(field: Dictionary,value: int) -> String:
	if not field.has("choices") and field.scale==1:
		return str(value)
	return super(field,value)

func display(i: int,value: int) -> String:
	return _display(_fields[i],value)

func describe(i: int) -> String:
	var name: String = _fields[i].label.get_slice(".",0)
	match name:
		"tank_gun":
			if _fields[i].label.begins_with("tank_gun.mg."):
				return "MBT, REC, INF, HAT, IFV" if fixture.roster.any(func(u: Dictionary) -> bool: return u.code=="REC") else "MBT, INF, HAT, IFV"
			return "MBT"
		"autocannon": return "IFV"
		"howitzer": return "SPG"
		"suppressed_rifles": return "SCT"
		"heavy_squad": return "HAT"
		"squad": return "INF"
		"atgm": return "ATGM"
		"terrain","detection","damage","turn_cost","road_cost","swap_extra","reverse_extra": return "Shared rule"
	for spec: Dictionary in fixture.roster:
		if name==spec.code:
			return spec.name
	return name

func record(turn: int,actor: String,action: String,proposal: PackedInt32Array) -> void:
	history.append({"turn":turn,"revision":revision,"actor":actor,"action":action,
		"time":Time.get_datetime_string_from_system(true),"before":current.duplicate(),"after":proposal.duplicate()})

func clear_offer() -> void:
	author = -1
	offered = PackedInt32Array()
	offer_id = -1

func install(candidate: PackedInt32Array,turn: int,actor: String,action: String) -> void:
	revision += 1
	record(turn,actor,action,candidate)
	current = candidate.duplicate()
	clear_offer()

func previous() -> PackedInt32Array:
	for i in range(history.size()-1,-1,-1):
		var entry := history[i]
		if entry.action in ["Applied","Approved","Restored"] and entry.before!=entry.after:
			return entry.before.duplicate()
	return PackedInt32Array()

func summary() -> Dictionary:
	var changes := differences(values,current)
	var log: Array[Dictionary] = []
	for entry in history:
		var row := entry.duplicate()
		row.changes = differences(entry.before,entry.after)
		row.erase("before")
		row.erase("after")
		log.append(row)
	return {"balance_revision":revision,"balance_id":JSON.stringify(Array(current)).sha256_text(),
		"balance_changes":changes,"balance_history":log}
