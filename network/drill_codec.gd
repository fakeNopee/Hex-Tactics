extends RefCounted

## Protocol 19. Every field is a little-endian signed 32-bit word. Only the
## host sends results. Unit identity, ownership and codes follow the fixture.
const MAX_BYTES := 1024
const MAX_STEPS := 32
const ORDERS := ["end","move","face","swap"]
const SNAPSHOT := 4
const REJECTION := 5
const ATTACK := 7 # Tag 6 is reserved for the fog snapshot.
const SQUAD_ATTACK := 8
const PURCHASE := 9
const ATGM_ATTACK := 10
const SCOUT_ATTACK := 11
const Reserves := preload("res://simulation/reserves.gd")
const AMMO := ["","AP","HE"]
const Territory := preload("res://simulation/territory.gd")
const ZONES := 5
const LOBBY := 12
const CODES := ["MBT","REC","INF","CMD","ATGM","SCT"]
const HEADER := 14+ZONES+2
const NO_ECONOMY := [0,0,-1,0,0,0,0,0,0,0,0]
const EVENTS := ["step","turned","swapped","turn_started","hit","purchased"]
const ERRORS := [
	"Invalid request","Duplicate request","Stale order","Unit unavailable",
	"Invalid route","Order unavailable","No connected route","Occupied hex",
	"Beyond movement range","Swap unavailable","Not enough MP to swap",
	"Invalid direction","Invalid rotation","Cliff blocks movement",
	"Invalid attack","Attack unavailable","Target unavailable","Target outside firing arc",
	"Weapons unavailable","No damage","Battle finished",
	"River blocks movement","Infantry only at ford","Use the bridge road",
	"Purchase unavailable","Spawn not controlled","Out of stock","Insufficient credits","Spawn unavailable",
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
	if packet.kind=="purchase":
		if packet.size()!=5 or not packet.get("index") is int or not packet.get("spawn") is int:
			return PackedByteArray()
		return _pack([PURCHASE,packet.revision,packet.request_id,packet.index,packet.spawn])
	if packet.kind=="attack":
		if packet.has("suppressed"):
			if packet.size()!=6 or not packet.suppressed is bool or not packet.suppressed:
				return PackedByteArray()
			return _pack([SCOUT_ATTACK,packet.revision,packet.request_id,packet.id,packet.target])
		if packet.has("missile"):
			if packet.size()!=7 or not packet.missile is bool or not packet.get("rifles") is bool or packet.missile==packet.rifles:
				return PackedByteArray()
			return _pack([ATGM_ATTACK,packet.revision,packet.request_id,packet.id,packet.target,int(packet.missile)])
		if not packet.has("ammo"):
			if packet.size()!=8 or not packet.get("rifles") is bool or not packet.get("light_at") is bool \
					or not packet.get("mg") is bool or not (packet.rifles or packet.light_at or packet.mg):
				return PackedByteArray()
			return _pack([SQUAD_ATTACK,packet.revision,packet.request_id,packet.id,packet.target,
				int(packet.rifles),int(packet.light_at),int(packet.mg)])
		if packet.size()!=7 or not packet.get("mg") is bool or packet.get("ammo") not in AMMO or (packet.ammo=="" and not packet.mg):
			return PackedByteArray()
		return _pack([ATTACK,packet.revision,packet.request_id,packet.id,packet.target,
			AMMO.find(packet.ammo),int(packet.mg)])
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

## Six three-bit card codes, with unused trailing digits set to zero.
## The host also validates membership and duplicates against this mode.
static func pack_cards(cards: Array) -> int:
	if cards.size()>Reserves.Deck.LIMIT:
		return 0
	var word := 0
	for i in cards.size():
		var code := CODES.find(cards[i])+1
		if code==0:
			return 0
		word |= code<<(3*i)
	return word

static func unpack_cards(word: int) -> Array:
	if word<1 or word>=(1<<(3*Reserves.Deck.LIMIT)):
		return []
	var cards := []
	while word>0:
		var code := word&7
		if code==0 or code>CODES.size():
			return []
		cards.append(CODES[code-1])
		word >>= 3
	return cards

## The recipient's credits, 18 two-bit command phases, five filtered
## owners and a fixed pair of words reserved for the final reveal.
static func append_economy(words: Array,packet: Dictionary) -> bool:
	if not packet.has("economy"):
		words.append_array(NO_ECONOMY)
		return true
	var data: Dictionary = packet.economy
	if data.control.size()!=ZONES or data.phases.size()!=18:
		return false
	var balance: int = data.credits
	words.append_array([(balance<<32)>>32,balance>>32])
	for start in [0,9]:
		var phases := 0
		for i in 9:
			phases |= int(data.phases[start+i])<<(2*i)
		words.append(phases)
	words.append_array(data.control)
	for side in 2:
		words.append(pack_cards(packet.decks[side]) if packet.winner>=0 else 0)
	return true

static func read_economy(w: PackedInt32Array,packet: Dictionary) -> bool:
	if w[12]==-1:
		return w.slice(10,HEADER)==PackedInt32Array(NO_ECONOMY)
	if w[11]<0:
		return false
	var phases: Array[int] = []
	for word in [w[12],w[13]]:
		if word<0 or word>0x3ffff:
			return false
		for i in 9:
			phases.append((word>>(2*i))&3)
	var owners: Array[int] = []
	for i in range(14,14+ZONES):
		if w[i]<Territory.Owner.UNKNOWN or w[i]>Territory.Owner.CONTESTED:
			return false
		owners.append(w[i])
	if packet.winner>=0:
		packet.decks = [unpack_cards(w[HEADER-2]),unpack_cards(w[HEADER-1])]
	elif w[HEADER-2]!=0 or w[HEADER-1]!=0:
		return false
	packet.economy = {"credits":(w[11]<<32)|(w[10]&0xffffffff),"phases":phases,"control":owners}
	return true

## Per slot, two biased six-bit coordinates, facing, HP and guest MP.
## Only the guest has a second word for its private reload clock.
## 84 + 33 × 12 + 8 × 20 = 640 bytes including the longest road move.
static func _snapshot_bytes(packet: Dictionary) -> PackedByteArray:
	var events: Array = packet.events
	var tag := -1 if events.is_empty() else EVENTS.find(events[0].kind)
	var words := [SNAPSHOT,packet.revision,packet.last_request,packet.rules,
		packet.team,packet.turn,packet.active,tag,events.size(),packet.winner]
	if not append_economy(words,packet):
		return PackedByteArray()
	for unit: Dictionary in packet.units:
		var slot: int = unit.get("hp",-1)
		if slot>0:
			var p: Vector2i = unit.pos
			var left: int = unit.get("left",0) if unit.team==1 else 0
			if p.x< -32 or p.x>=32 or p.y< -32 or p.y>=32 or unit.facing<0 or unit.facing>5 \
					or slot>15 or left<0 or left>15:
				return PackedByteArray()
			slot = (p.x+32)|((p.y+32)<<6)|(unit.facing<<12)|(slot<<15)|(left<<19)
		words.append(slot)
		if unit.team==1:
			words.append(unit.get("primary_ready",0))
	for event: Dictionary in events:
		if tag < 0 or event.kind != EVENTS[tag]:
			return PackedByteArray()
		if event.kind=="turn_started":
			continue
		if event.kind=="hit":
			words.append_array([event.id,event.pos.x,event.pos.y,event.before,event.remaining])
			continue
		for change: Dictionary in event.changes:
			words.append(change.id)
			_piece_words(words,change,packet.units[change.id].team==1)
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
		return _order(words,Reserves.new(roster).types.size(),roster.size())
	if words[0] == REJECTION and words.size() == 4 and words[2] > 0 and words[3] >= 0 and words[3] < ERRORS.size():
		return {"revision":words[1],"request_id":words[2],"error":ERRORS[words[3]]}
	if words[0] == SNAPSHOT:
		return _snapshot(words,roster)
	return {}

static func _order(w: PackedInt32Array, units: int,types: int) -> Dictionary:
	if w[2] == 0 or w[2] > w[1]+1:
		return {}
	if w[0]==PURCHASE:
		if w.size()!=5 or w[3]<0 or w[3]>=types or w[4] not in [0,1]:
			return {}
		return {"kind":"purchase","revision":w[1],"request_id":w[2],"index":w[3],"spawn":w[4]}
	if w[0]==SCOUT_ATTACK:
		if w.size()!=5 or w[3]<0 or w[3]>=units or w[4]<0 or w[4]>=units:
			return {}
		return {"kind":"attack","revision":w[1],"request_id":w[2],"id":w[3],"target":w[4],"suppressed":true}
	if w[0]==ATGM_ATTACK:
		if w.size()!=6 or w[3]<0 or w[3]>=units or w[4]<0 or w[4]>=units or w[5] not in [0,1]:
			return {}
		return {"kind":"attack","revision":w[1],"request_id":w[2],"id":w[3],"target":w[4],
			"missile":w[5]==1,"rifles":w[5]==0}
	if w[0] in [ATTACK,SQUAD_ATTACK]:
		if w.size()!=(8 if w[0]==SQUAD_ATTACK else 7) or w[3]<0 or w[3]>=units or w[4]<0 or w[4]>=units:
			return {}
		if w[0]==SQUAD_ATTACK:
			if w[5] not in [0,1] or w[6] not in [0,1] or w[7] not in [0,1] or w[5]+w[6]+w[7]==0:
				return {}
			return {"kind":"attack","revision":w[1],"request_id":w[2],"id":w[3],"target":w[4],
				"rifles":w[5]==1,"light_at":w[6]==1,"mg":w[7]==1}
		if w[5]<0 or w[5]>=AMMO.size() or w[6] not in [0,1] or (w[5]==0 and w[6]==0):
			return {}
		return {"kind":"attack","revision":w[1],"request_id":w[2],"id":w[3],"target":w[4],
			"ammo":AMMO[w[5]],"mg":w[6]==1}
	if w[0] < 0 or w[0] >= ORDERS.size():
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
	var slots := Reserves.new(roster)
	var count := slots.types.size()>>1
	if w.size() < HEADER+3*count or count == 0 or w[4] not in [0,1] or w[9] not in [-1,0,1,Reserves.Deck.DRAW]:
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
	var cursor := HEADER
	var refreshed: Array[Dictionary] = []
	for id in range(2*count):
		var unit := {"id":id,"team":slots.sides[id],"code":roster[slots.types[id]].code}
		var slot := w[cursor]
		var width := 2 if unit.team==1 else 1
		var clock := w[cursor+1] if unit.team==1 else 0
		if slot in [-1,0]:
			if clock!=0:
				return {}
			if slot==0:
				unit.hp = 0
		else:
			if slot<0 or slot>=(1<<23) or clock<0:
				return {}
			unit.pos = Vector2i((slot&63)-32,((slot>>6)&63)-32)
			unit.facing = (slot>>12)&7
			unit.hp = (slot>>15)&15
			if unit.facing>5 or unit.hp==0 or (unit.team==0 and slot>>19!=0):
				return {}
			if unit.team==1:
				unit.left = slot>>19
				if clock!=0:
					unit.primary_ready = clock
			if tag==EVENTS.find("turn_started") and unit.team==w[4]:
				var change := {"id":id,"pos":unit.pos,"facing":unit.facing}
				if unit.team==1:
					change.left = unit.left
				refreshed.append(change)
		cursor += width
		units.append(unit)
	for i in range(amount):
		if EVENTS[tag]=="hit":
			if cursor+5!=w.size() or w[cursor]<0 or w[cursor]>=units.size():
				return {}
			events.append({"kind":"hit","revision":w[1],"rules":w[3],"turn":w[5]-int(w[9]<0),
				"team":1-w[4] if w[9]<0 else w[4],"id":w[cursor],"pos":Vector2i(w[cursor+1],w[cursor+2]),
				"before":w[cursor+3],"remaining":w[cursor+4]})
			cursor += 5
			continue
		var changes: Array[Dictionary] = []
		if EVENTS[tag]=="turn_started":
			changes = refreshed
		var size: int = [1,1,2,0,0,1][tag]
		for j in range(size):
			if cursor+4 > w.size():
				return {}
			var id := w[cursor]
			if id < 0 or id >= units.size() or units[id].team != w[4]:
				return {}
			var change := {"id":id,"pos":Vector2i(w[cursor+1],w[cursor+2]),"facing":w[cursor+3]}
			cursor += 4
			if units[id].team==1:
				if cursor == w.size():
					return {}
				change.left = w[cursor]
				cursor += 1
			changes.append(change)
		events.append({"kind":EVENTS[tag],"revision":w[1],"rules":w[3],"team":w[4],"turn":w[5],"changes":changes})
	if cursor != w.size():
		return {}
	var packet := {"revision":w[1],"last_request":w[2],"rules":w[3],"team":w[4],
		"turn":w[5],"active":w[6],"winner":w[9],"units":units,"events":events}
	return packet if read_economy(w,packet) else {}
