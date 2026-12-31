extends RefCounted

## Protocol 3. Every field is a little-endian signed 32-bit word. Only the
## host sends results. Unit identity, ownership and codes follow the fixture.
const MAX_BYTES := 1024
const MAX_STEPS := 32
const ORDERS := ["end","move","face","swap"]
const SNAPSHOT := 4
const REJECTION := 5
const EVENTS := ["step","turned","swapped","turn_started"]
const ERRORS := [
	"Invalid request","Duplicate request","Stale order","Unit unavailable",
	"Invalid route","Order unavailable","No connected route","Occupied hex",
	"Beyond movement range","Swap unavailable","Not enough MP to swap",
	"Invalid direction","Invalid rotation","Cliff blocks movement",
]

static func _pack(words: Array) -> PackedByteArray:
	var data := PackedByteArray()
	if words.size()*4 > MAX_BYTES:
		return data
	data.resize(words.size()*4)
	for i in range(words.size()):
		if not words[i] is int or words[i] < -2147483648 or words[i] > 2147483647:
			return PackedByteArray()
		data.encode_s32(i*4,words[i])
	return data

## Only trusted local structures reach the encoder. Never serialize a whole
## dictionary or an arbitrary error string, even if the host adds new fields.
static func encode(packet: Dictionary) -> PackedByteArray:
	if packet.has("error"):
		return _pack([REJECTION,packet.revision,packet.request_id,maxi(0,ERRORS.find(packet.error))])
	if packet.has("units"):
		return _snapshot_bytes(packet)
	var tag := ORDERS.find(packet.kind)
	var words := [tag,packet.revision,packet.request_id]
	match packet.kind:
		"end": pass
		"face": words.append_array([packet.id,packet.facing])
		"swap": words.append_array([packet.id,packet.ally])
		"move":
			if packet.path.is_empty() or packet.path.size() > MAX_STEPS:
				return PackedByteArray()
			words.append_array([packet.id,int(packet.reverse),packet.path.size()])
			for point: Vector2i in packet.path:
				words.append_array([point.x,point.y])
		_: return PackedByteArray()
	return _pack(words)

static func _piece_words(words: Array, piece: Dictionary, guest: bool) -> void:
	words.append_array([piece.pos.x,piece.pos.y,piece.facing])
	if guest:
		words.append(piece.left)

## One result contains either no events (initial), a sequence of steps,
## or a single turn, swap or refresh. Changes share the result header.
static func _snapshot_bytes(packet: Dictionary) -> PackedByteArray:
	var count: int = packet.units.size() >> 1
	var events: Array = packet.events
	var tag := -1 if events.is_empty() else EVENTS.find(events[0].kind)
	var words := [SNAPSHOT,packet.revision,packet.last_request,packet.rules,
		packet.team,packet.turn,packet.active,tag,events.size()]
	for unit: Dictionary in packet.units:
		_piece_words(words,unit,unit.id >= count)
	for event: Dictionary in events:
		if tag < 0 or event.kind != EVENTS[tag]:
			return PackedByteArray()
		for change: Dictionary in event.changes:
			words.append(change.id)
			_piece_words(words,change,change.id >= count)
	return _pack(words)

## Reject wrong directions, partial words and trailing fields before dispatch.
static func decode(data: PackedByteArray, receiving_host: bool, roster: Array) -> Dictionary:
	if data.size() < 12 or data.size() > MAX_BYTES or data.size()%4 != 0:
		return {}
	var words := PackedInt32Array()
	words.resize(data.size() >> 2)
	for i in range(words.size()):
		words[i] = data.decode_s32(i*4)
	if words[1] < 0 or words[2] < 0:
		return {}
	if receiving_host:
		return _order(words,roster.size()*2)
	if words[0] == REJECTION and words.size() == 4 and words[2] > 0 and words[3] >= 0 and words[3] < ERRORS.size():
		return {"revision":words[1],"request_id":words[2],"error":ERRORS[words[3]]}
	if words[0] == SNAPSHOT:
		return _snapshot(words,roster)
	return {}

static func _order(w: PackedInt32Array, units: int) -> Dictionary:
	if w[0] < 0 or w[0] >= ORDERS.size() or w[2] == 0 or w[2] > w[1]+1:
		return {}
	var order := {"kind":ORDERS[w[0]],"revision":w[1],"request_id":w[2]}
	if order.kind == "end":
		return order if w.size() == 3 else {}
	if w.size() < 5 or w[3] < 0 or w[3] >= units:
		return {}
	order.id = w[3]
	if order.kind == "move":
		var length := w.size()-6
		if length < 2 or length > 2*MAX_STEPS or w[4] not in [0,1] or length != 2*w[5]:
			return {}
		order.reverse = w[4] == 1
		var path: Array[Vector2i] = []
		for i in range(6,w.size(),2):
			if absi(w[i]) > 32767 or absi(w[i+1]) > 32767:
				return {}
			path.append(Vector2i(w[i],w[i+1]))
		order.path = path
	elif w.size() != 5 or w[4] < 0:
		return {}
	elif order.kind == "face" and w[4] < 6:
		order.facing = w[4]
	elif order.kind == "swap" and w[4] < units:
		order.ally = w[4]
	else:
		return {}
	return order

## Bounds and shape here, board and revision checks in DrillView.apply_snapshot.
static func _snapshot(w: PackedInt32Array, roster: Array) -> Dictionary:
	var count := roster.size()
	if w.size() < 9+7*count or count == 0:
		return {}
	var tag := w[7]
	var amount := w[8]
	if w[1] == 0:
		if tag != -1 or amount != 0:
			return {}
	elif tag < 0 or tag >= EVENTS.size() or amount < 1 or amount > MAX_STEPS or (tag != 0 and amount != 1):
		return {}
	var units: Array[Dictionary] = []
	var events: Array[Dictionary] = []
	var cursor := 9
	for id in range(2*count):
		var unit := {"id":id,"pos":Vector2i(w[cursor],w[cursor+1]),"facing":w[cursor+2],
			"team":int(id >= count),"code":roster[id%count].code}
		cursor += 3
		if id >= count:
			unit.left = w[cursor]
			cursor += 1
		units.append(unit)
	for i in range(amount):
		var changes: Array[Dictionary] = []
		var size: int = [1,1,2,count][tag]
		for j in range(size):
			if cursor+4 > w.size():
				return {}
			var id := w[cursor]
			if id < 0 or id >= units.size() or units[id].team != w[4]:
				return {}
			var change := {"id":id,"pos":Vector2i(w[cursor+1],w[cursor+2]),"facing":w[cursor+3]}
			cursor += 4
			if id >= count:
				if cursor == w.size():
					return {}
				change.left = w[cursor]
				cursor += 1
			changes.append(change)
		events.append({"kind":EVENTS[tag],"revision":w[1],"rules":w[3],"team":w[4],"turn":w[5],"changes":changes})
	if cursor != w.size():
		return {}
	return {"revision":w[1],"last_request":w[2],"rules":w[3],"team":w[4],
		"turn":w[5],"active":w[6],"units":units,"events":events}
