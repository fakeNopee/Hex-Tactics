extends RefCounted

## Protocol 55 payload. Every field is a little-endian signed 32-bit word. Only the
## host sends results. Unit identity, ownership and codes follow the fixture.
const MAX_BYTES := 1024
const CHUNK := MAX_BYTES-16
const MAX_RESULT := 4*CHUNK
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
const AMMO := ["","AP","HE","AC"]
const Territory := preload("res://simulation/territory.gd")
const ZONE_COUNTS := [2,3,4,5,6,7,8,9,10,11,12,13,14,15]
# All playable boards fit the centered XL grid. A position uses 14 bits.
const GRID_WIDTH := 150
const GRID_HEIGHT := 90
const POS_MASK := (1<<14)-1
const SKY_FLAG := 1<<10 # Low ten bits count trail cells.
const RIDER_FLAG := 1<<25
const GRID_SIZE := GRID_WIDTH*GRID_HEIGHT
const LOBBY := 12
const TRANSPORT := 22
const SHELL := 23
const RECOVER := 24
const Blast := preload("res://simulation/howitzer.gd")
const TRANSFERS := preload("res://simulation/match.gd").TRANSPORT
const CODES := ["MBT","REC","INF","CMD","ATGM","SCT","HAT","IFV","SPG"]
const HEADER := 15+2+4
const NO_ECONOMY := [0,0,-1,0,0,0,0,-1,-1,0,0]
const EVENTS := ["step","turned","swapped","turn_started","hit","purchased","board","unload","exit","shell"]
const ERRORS := [
	"Invalid request","Duplicate request","Stale order","Unit unavailable",
	"Invalid route","Order unavailable","No connected route","Occupied hex",
	"Beyond movement range","Swap unavailable","Not enough MP to swap",
	"Invalid direction","Invalid rotation","Cliff blocks movement",
	"Invalid attack","Attack unavailable","Target unavailable","Target outside firing arc",
	"Weapons unavailable","No damage","Battle finished",
	"River blocks movement","Infantry only at ford","Use the bridge road",
	"Recovery unavailable","Already recovering","Full health",
	"Invalid passenger","Transport unavailable","No legal exit","Not enough MP",
	"Purchase unavailable","Spawn not controlled","Out of stock","Insufficient credits","Spawn unavailable",
]

static func _pack(words: Array) -> PackedByteArray:
	var data := PackedByteArray()
	if words.size()*4 > MAX_RESULT:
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
	if packet.kind=="recover":
		if packet.size()!=4 or not packet.get("id") is int:
			return PackedByteArray()
		return _pack([RECOVER,packet.revision,packet.request_id,packet.id])
	if packet.kind=="shell":
		if packet.size()!=5 or not packet.get("dest") is Vector2i or not packet.get("id") is int:
			return PackedByteArray()
		return _pack([SHELL,packet.revision,packet.request_id,packet.id,packet.dest.x,packet.dest.y])
	if packet.kind in TRANSFERS:
		if packet.size()!=5 or not packet.get("dest") is Vector2i or not packet.get("id") is int:
			return PackedByteArray()
		return _pack([TRANSPORT,packet.revision,packet.request_id,TRANSFERS.find(packet.kind),packet.id,packet.dest.x,packet.dest.y])
	if packet.kind=="purchase":
		if packet.size()!=5+int(packet.has("cargo")) or not packet.get("index") is int or not packet.get("spawn") is int:
			return PackedByteArray()
		if packet.has("cargo"):
			if packet.cargo is int and packet.cargo>=0:
				return _pack([PURCHASE,packet.revision,packet.request_id,packet.index,packet.spawn,packet.cargo])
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

## Six four-bit card codes, with unused trailing digits set to zero.
## The host also validates membership and required commands against this mode.
static func pack_cards(cards: Array) -> int:
	if cards.size()>Reserves.Deck.LIMIT:
		return 0
	var word := 0
	for i in cards.size():
		var code := CODES.find(cards[i])+1
		if code==0:
			return 0
		word |= code<<(4*i)
	return word

static func unpack_cards(word: int) -> Array:
	if word<1 or word>=(1<<(4*Reserves.Deck.LIMIT)):
		return []
	var cards := []
	while word>0:
		var code := word&15
		if code==0 or code>CODES.size():
			return []
		cards.append(CODES[code-1])
		word >>= 4
	return cards

## The recipient's credits, 36 two-bit command phases, a zone count
## and two bits per public owner, two timing words and a fixed pair of words reserved for the final reveal.
static func append_economy(words: Array,packet: Dictionary) -> bool:
	if not packet.has("economy"):
		words.append_array(NO_ECONOMY)
		return true
	var data: Dictionary = packet.economy
	if data.control.size() not in ZONE_COUNTS or data.phases.size()!=36:
		return false
	var balance: int = data.credits
	words.append_array([(balance<<32)>>32,balance>>32])
	for start in [0,12,24]:
		var phases := 0
		for i in 12:
			phases |= int(data.phases[start+i])<<(2*i)
		words.append(phases)
	var owners := 0
	for i in data.control.size():
		var owner: int = data.control[i]
		if owner<Territory.Owner.NEUTRAL or owner>Territory.Owner.CONTESTED:
			return false
		owners |= (owner+1)<<(2*i)
	words.append_array([data.control.size(),owners])
	words.append_array(packet.get("timing",[-1,-1]))
	for side in 2:
		words.append(pack_cards(packet.decks[side]) if packet.winner>=0 else 0)
	return true

static func read_economy(w: PackedInt32Array,packet: Dictionary) -> bool:
	if w[12]==-1:
		return w.slice(10,HEADER)==PackedInt32Array(NO_ECONOMY)
	if w[11]<0:
		return false
	var phases: Array[int] = []
	for word in [w[12],w[13],w[14]]:
		if word<0 or word>0xffffff:
			return false
		for i in 12:
			phases.append((word>>(2*i))&3)
	var owners: Array[int] = []
	if w[15] not in ZONE_COUNTS or w[16]>>(2*w[15])!=0:
		return false
	for i in w[15]:
		owners.append(((w[16]>>(2*i))&3)-1)
	if w[HEADER-4]!=-1 or w[HEADER-3]!=-1:
		packet.timing = [w[HEADER-4],w[HEADER-3]]
	if packet.winner>=0:
		packet.decks = [unpack_cards(w[HEADER-2]),unpack_cards(w[HEADER-1])]
	elif w[HEADER-2]!=0 or w[HEADER-1]!=0:
		return false
	packet.economy = {"credits":(w[11]<<32)|(w[10]&0xffffffff),"phases":phases,"control":owners}
	return true

## A 30-bit positive word for each group of public slots. The mask is built
## only from a seat's visible pieces, losses and already disclosed contacts.
static func masks(count: int) -> Array:
	var result := []
	if count>8:
		result.resize(ceili(count/30.0))
		result.fill(0)
	return result

static func mark(mask: Array,id: int) -> void:
	if not mask.is_empty():
		mask[floori(id/30.0)] |= 1<<(id%30)

static func present(mask: Array,id: int) -> bool:
	return mask.is_empty() or (mask[floori(id/30.0)] & (1<<(id%30)))!=0

static func read_masks(data: PackedInt32Array,count: int,mask: Array) -> bool:
	if data.size()<HEADER+mask.size():
		return false
	for i in mask.size():
		var word := data[HEADER+i]
		if word<0 or word>=(1<<mini(30,count-30*i)):
			return false
		mask[i] = word
	return true

## Per slot, a 14-bit offset position, facing, HP and guest MP.
## Only the guest has a second word for its private reload clock.
## Larger filtered results are split by DrillLink before transmission.
static func _snapshot_bytes(packet: Dictionary) -> PackedByteArray:
	var events: Array = packet.events
	var tag := -1 if events.is_empty() else EVENTS.find(events[0].kind)
	var words := [SNAPSHOT,packet.revision,packet.last_request,packet.rules,
		packet.team,packet.turn,packet.active,tag,events.size(),packet.winner]
	if not append_economy(words,packet):
		return PackedByteArray()
	var mask := masks(packet.units.size())
	for id in packet.units.size():
		if packet.units[id].has("hp"):
			mark(mask,id)
	words.append_array(mask)
	for id in packet.units.size():
		if not present(mask,id):
			continue
		var unit: Dictionary = packet.units[id]
		var slot: int = unit.get("hp",-1)
		if unit.has("aboard"):
			if slot<=0 or slot>15 or unit.aboard<0 or unit.aboard>=packet.units.size() or unit.has("pos"):
				return PackedByteArray()
			slot = RIDER_FLAG|(slot<<17)|unit.aboard
		elif slot>0:
			var p: Vector2i = unit.pos
			var left: int = unit.get("left",0) if unit.team==1 else 0
			var pos := _hex(p)
			if pos<0 or unit.facing<0 or unit.facing>5 \
					or slot>15 or left<0 or left>15:
				return PackedByteArray()
			slot = pos|(unit.facing<<14)|(slot<<17)|(left<<21)
		words.append(slot)
		if unit.team==1:
			words.append(unit.get("primary_ready",0))
	for event: Dictionary in events:
		if tag < 0 or event.kind != EVENTS[tag]:
			return PackedByteArray()
		if event.kind=="shell":
			var payload := shell_words(event)
			if payload.is_empty():
				return PackedByteArray()
			words.append_array(payload)
			continue
		if event.kind in TRANSFERS:
			words.append_array([event.id,event.pos.x,event.pos.y])
			continue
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
static func decode(data: PackedByteArray, receiving_host: bool, roster: Array, slots: Reserves = null) -> Dictionary:
	if data.size() < 12 or data.size() > (MAX_BYTES if receiving_host else MAX_RESULT) or data.size()%4 != 0:
		return {}
	var words := PackedInt32Array()
	words.resize(data.size() >> 2)
	for i in range(words.size()):
		words[i] = data.decode_s32(i*4)
	if words[1] < 0 or words[2] < 0:
		return {}
	if receiving_host:
		return _order(words,slots if slots else Reserves.new(roster),roster)
	if words[0] == REJECTION and words.size() == 4 and words[2] > 0 and words[3] >= 0 and words[3] < ERRORS.size():
		return {"revision":words[1],"request_id":words[2],"error":ERRORS[words[3]]}
	if words[0] == SNAPSHOT:
		return _snapshot(words,roster)
	return {}

static func _order(w: PackedInt32Array,slots: Reserves,roster: Array) -> Dictionary:
	var units := slots.types.size()
	var types := roster.size()
	if w[2] == 0 or w[2] > w[1]+1:
		return {}
	if w[0]==RECOVER:
		if w.size()!=4 or w[3]<0 or w[3]>=units or roster[slots.types[w[3]]].get("copies",0)<1:
			return {}
		return {"kind":"recover","revision":w[1],"request_id":w[2],"id":w[3]}
	if w[0]==SHELL:
		if w.size()!=6 or w[3]<0 or w[3]>=units or roster[slots.types[w[3]]].code!="SPG" \
				or _hex(Vector2i(w[4],w[5]))<0:
			return {}
		return {"kind":"shell","revision":w[1],"request_id":w[2],"id":w[3],"dest":Vector2i(w[4],w[5])}
	if w[0]==TRANSPORT:
		if w.size()!=7 or w[3]<0 or w[3]>=TRANSFERS.size() or w[4]<0 or w[4]>=units:
			return {}
		return {"kind":TRANSFERS[w[3]],"revision":w[1],"request_id":w[2],"id":w[4],"dest":Vector2i(w[5],w[6])}
	if w[0]==PURCHASE:
		if w.size() not in [5,6] or w[3]<0 or w[3]>=types or w[4] not in [0,1]:
			return {}
		var request := {"kind":"purchase","revision":w[1],"request_id":w[2],"index":w[3],"spawn":w[4]}
		if w.size()==6:
			if w[5]<0 or w[5]>=types:
				return {}
			request.cargo = w[5]
		return request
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
		var ifv: bool = roster[slots.types[w[3]]].code=="IFV"
		if w[5]!=0 and (AMMO[w[5]]=="AC")!=ifv:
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
	var mask := masks(2*count)
	if not read_masks(w,2*count,mask) or count == 0 or w[4] not in [0,1] or w[9] not in [-1,0,1,Reserves.Deck.DRAW]:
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
	var cursor := HEADER+mask.size()
	var refreshed: Array[Dictionary] = []
	for id in range(2*count):
		var unit := {"id":id,"team":slots.sides[id],"code":roster[slots.types[id]].code}
		if not present(mask,id):
			units.append(unit)
			continue
		var width := 2 if unit.team==1 else 1
		if cursor+width>w.size() or (not mask.is_empty() and w[cursor]<0):
			return {}
		var slot := w[cursor]
		var clock := w[cursor+1] if unit.team==1 else 0
		if slot in [-1,0]:
			if clock!=0:
				return {}
			if slot==0:
				unit.hp = 0
		elif slot & RIDER_FLAG:
			var carrier := slot&0x3ff
			var hp := (slot>>17)&15
			if slot!=(RIDER_FLAG|(hp<<17)|carrier) or carrier>=2*count or hp==0 or clock<0:
				return {}
			unit.aboard = carrier
			unit.hp = hp
			if clock:
				unit.primary_ready = clock
		else:
			if slot<0 or slot>=RIDER_FLAG or clock<0:
				return {}
			if (slot&POS_MASK)>=GRID_SIZE:
				return {}
			unit.pos = _point(slot)
			unit.facing = (slot>>14)&7
			unit.hp = (slot>>17)&15
			if unit.facing>5 or unit.hp==0 or (unit.team==0 and slot>>21!=0):
				return {}
			if unit.team==1:
				unit.left = slot>>21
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
		if EVENTS[tag]=="shell":
			var report := read_shell(w.slice(cursor),units.size())
			if report.is_empty():
				return {}
			events.append(report)
			cursor = w.size()
			continue
		if EVENTS[tag] in TRANSFERS:
			if cursor+3!=w.size() or w[cursor]<0 or w[cursor]>=units.size():
				return {}
			var handoff: bool = EVENTS[tag]!="exit"
			events.append({"kind":EVENTS[tag],"revision":w[1],"rules":w[3],"turn":w[5]-int(handoff),
				"team":1-w[4] if handoff else w[4],"id":w[cursor],"pos":Vector2i(w[cursor+1],w[cursor+2])})
			cursor += 3
			continue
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

## Encode offset columns so the western and eastern corners are both
## representable. Arithmetic shift floors negative odd rows as well.
static func _hex(p: Vector2i) -> int:
	var x := p.x+(p.y>>1)+(GRID_WIDTH>>1)
	var y := p.y+(GRID_HEIGHT>>1)
	if x<0 or x>=GRID_WIDTH or y<0 or y>=GRID_HEIGHT:
		return -1
	return y*GRID_WIDTH+x

static func _point(word: int) -> Vector2i:
	var index := word&POS_MASK
	var r := floori(float(index)/GRID_WIDTH)-(GRID_HEIGHT>>1)
	return Vector2i(index%GRID_WIDTH-(GRID_WIDTH>>1)-(r>>1),r)

## Both modes encode only the recipient's impact and observed arc.
static func shell_words(event: Dictionary) -> Array:
	var filtered := event.has("sky")
	if event.size()!=5+int(filtered) or event.hits.size()>Blast.MAX_HITS or event.trail.size()>Blast.MAX_TRAIL \
			or (filtered and (event.trail.is_empty() or event.sky.size()!=event.trail.size())):
		return []
	var dest := -1 if event.pos==Blast.Rules.NONE else _hex(event.pos)
	if dest<0 and event.pos!=Blast.Rules.NONE:
		return []
	var words := [event.turn,dest,event.hits.size(),event.trail.size()|(SKY_FLAG if filtered else 0)]
	for hit: Dictionary in event.hits:
		var pos := _hex(hit.pos)
		if pos<0 or hit.id<0 or hit.id>=1024 or hit.before>15 or hit.remaining<0 or hit.remaining>=hit.before:
			return []
		# The top HP bit occupies the sign bit of this transport word.
		var packed: int = pos|(hit.id<<14)|(hit.before<<24)|(hit.remaining<<28)
		words.append((packed<<32)>>32)
	# Pack the observed band and break above the 14-bit map index.
	for i in event.trail.size():
		var point := _hex(event.trail[i])
		var sample: int = event.sky[i] if filtered else 0
		if point<0 or sample<0 or (sample&~Blast.BREAK)>Blast.MAX_BAND:
			return []
		words.append(point|(sample<<14))
	return words

static func read_shell(w: PackedInt32Array,count: int) -> Dictionary:
	if w.size()<4 or w[0]<1 or w[1]< -1 or w[1]>=GRID_SIZE or w[2]<0 or w[2]>Blast.MAX_HITS \
			or w[3]<0 or w[3]>=2*SKY_FLAG:
		return {}
	var length := w[3]&(SKY_FLAG-1)
	var filtered := w[3]>=SKY_FLAG
	if length>Blast.MAX_TRAIL or (filtered and length==0) or w.size()!=4+w[2]+length:
		return {}
	var hits: Array[Dictionary] = []
	for i in w[2]:
		var value := w[4+i]
		var id := (value>>14)&1023
		var before := (value>>24)&15
		var remaining := (value>>28)&15
		if (value&POS_MASK)>=GRID_SIZE or id>=count or remaining<0 or remaining>=before:
			return {}
		hits.append({"id":id,"pos":_point(value),"before":before,"remaining":remaining})
	var trail: Array[Vector2i] = []
	var sky: Array[int] = []
	for i in length:
		var value := w[4+w[2]+i]
		var sample := value>>14
		if value<0 or (value&POS_MASK)>=GRID_SIZE or (sample&~Blast.BREAK)>Blast.MAX_BAND or (not filtered and sample!=0):
			return {}
		trail.append(_point(value))
		if filtered:
			sky.append(sample)
	var result := {"kind":"shell","turn":w[0],"pos":Blast.Rules.NONE if w[1]<0 else _point(w[1]),
		"hits":hits,"trail":trail}
	if filtered:
		result.sky = sky
	return result
