extends RefCounted

## Protocol 20. A mover can cross sightlines to 23 stationary contacts
## on each of 12 steps. Report each contact position once per packet.
## 84 + 74 × 7 + 12 × 3 + 23 × (3 + 11) = 960 bytes in that case.
## The waiting player sees at most one moving contact per step.
const Common := preload("res://network/drill_codec.gd")
const SNAPSHOT := 6
const HEADER := Common.HEADER
const WIDTH := 7
const LAST := 7
const DEAD := 8
const REPORTS := ["step","turned","spotted","lost","hidden","turn","hit","purchased"]
const MAX_REPORTS := 12*(1+23)
const SLOT_COUNTS := [8,74]
const REPEAT_SPOTTED := 80
const REPEAT_LOST := 160

## Two signed six-bit axial coordinates, biased by 32. The high four
## bits of the word hold either friendly MP or the observation kind.
static func _coords(p: Vector2i) -> int:
	if p.x< -32 or p.x>=32 or p.y< -32 or p.y>=32:
		return -1
	return (p.x+32) | ((p.y+32)<<6)

static func _point(word: int) -> Vector2i:
	return Vector2i((word&63)-32,((word>>6)&63)-32)

static func encode(packet: Dictionary) -> PackedByteArray:
	if not packet.has("units"):
		return Common.encode(packet)
	var count: int = packet.units.size()
	if count not in SLOT_COUNTS or packet.events.size()>MAX_REPORTS:
		return PackedByteArray()
	var words := [SNAPSHOT,packet.revision,packet.last_request,packet.rules,
		packet.team,packet.turn,packet.active,int(packet.paused),packet.events.size(),packet.winner]
	if not Common.append_economy(words,packet):
		return PackedByteArray()
	var data := Common._pack(words)
	if data.is_empty():
		return data
	data.resize(HEADER*4+count*WIDTH)
	for id in count:
		var piece: Dictionary = packet.units[id]
		var at := HEADER*4+id*WIDTH
		# Only Red receives a wire snapshot. The first four units per
		# side are opening slots, then the remaining copies for Blue and Red.
		var mine := (id>=4 and id<8) or id>=8+((count-8)>>1)
		if piece.is_empty():
			continue
		if piece=={"hp":0}:
			data[at] = DEAD
			continue
		if piece.has("last") and not mine and piece.size()==2:
			var last := _coords(piece.last)
			if last<0 or piece.age<0 or piece.age>2147483647:
				return PackedByteArray()
			data[at] = LAST
			data.encode_u16(at+1,last)
			data.encode_s32(at+3,piece.age)
			continue
		if not piece.has_all(["pos","facing","hp"]) or piece.has("left")!=mine \
				or piece.size()!=3+int(mine)+int(mine and piece.has("primary_ready")):
			return PackedByteArray()
		var pos := _coords(piece.pos)
		var left: int = piece.get("left",0)
		var ready: int = piece.get("primary_ready",0)
		if pos<0 or piece.hp<1 or piece.hp>15 or piece.facing<0 or piece.facing>5 \
				or left<0 or left>15 or ready<0 or ready>2147483647:
			return PackedByteArray()
		data[at] = (piece.hp<<4)|(piece.facing+1)
		data.encode_u16(at+1,pos|(left<<12))
		data.encode_s32(at+3,ready)
	# Only reuse coordinates from a report already disclosed to this seat
	# in this same packet. No access to earlier turns or hidden positions.
	var reported: Dictionary[int,Vector2i] = {}
	for event: Dictionary in packet.events:
		var tag := REPORTS.find(event.kind)
		var id: int = event.get("id",0)
		var p: Vector2i = event.get("pos",Vector2i.ZERO)
		var hit: bool = event.kind=="hit"
		if tag<0 or id<0 or id>=count or event.size()!=(1 if event.kind in ["hidden","turn"] else (6 if hit else 3)):
			return PackedByteArray()
		if event.kind in ["spotted","lost"]:
			if reported.get(id)==p:
				data.append(id + (REPEAT_SPOTTED if event.kind=="spotted" else REPEAT_LOST))
				continue
			reported[id] = p
		var coords := _coords(p)
		if coords<0:
			return PackedByteArray()
		data.append(id)
		data.append(coords&255)
		data.append((tag<<4)|(coords>>8))
		if hit:
			data.append_array(Common._pack([event.turn,event.before,event.remaining]))
	return data if data.size()<=Common.MAX_BYTES else PackedByteArray()

static func decode(data: PackedByteArray, receiving_host: bool, roster: Array) -> Dictionary:
	if roster.size() not in [4,6] or data.size()<12 or data.size()>Common.MAX_BYTES:
		return {}
	if receiving_host or data.decode_s32(0)==Common.REJECTION:
		return Common.decode(data,receiving_host,roster)
	var slots := Common.Reserves.new(roster)
	var count := slots.types.size()
	var cursor := HEADER*4+count*WIDTH
	if count not in SLOT_COUNTS or data.decode_s32(0)!=SNAPSHOT or data.size()<cursor:
		return {}
	var w := PackedInt32Array()
	for i in HEADER:
		w.append(data.decode_s32(i*4))
	if w[1]<0 or w[2]<0 or w[7] not in [0,1] or w[8]<0 or w[8]>MAX_REPORTS or w[9] not in [-1,0,1,Common.Reserves.Deck.DRAW]:
		return {}
	var units: Array[Dictionary] = []
	for id in count:
		var at := HEADER*4+id*WIDTH
		var tag := data[at]&15
		var hp := data[at]>>4
		var word := data.decode_u16(at+1)
		var left := word>>12
		var clock := data.decode_s32(at+3)
		var mine := slots.sides[id]==1
		if clock<0:
			return {}
		match tag:
			0,DEAD:
				if hp!=0 or word!=0 or clock!=0:
					return {}
				units.append({} if tag==0 else {"hp":0})
			LAST:
				if mine or hp!=0 or left!=0:
					return {}
				units.append({"last":_point(word),"age":clock})
			1,2,3,4,5,6:
				if hp==0:
					return {}
				var item := {"pos":_point(word),"facing":tag-1,"hp":hp}
				if mine:
					item.left = left
					if clock!=0:
						item.primary_ready = clock
				elif left!=0 or clock!=0:
					return {}
				units.append(item)
			_: return {}
	var events: Array[Dictionary] = []
	var reported: Dictionary[int,Vector2i] = {}
	for index in w[8]:
		if cursor>=data.size():
			return {}
		var id := data[cursor]%REPEAT_SPOTTED
		var flag := data[cursor]-id
		cursor += 1
		if id>=count:
			return {}
		if flag!=0:
			if flag not in [REPEAT_SPOTTED,REPEAT_LOST] or not reported.has(id):
				return {}
			events.append({"kind":"spotted" if flag==REPEAT_SPOTTED else "lost","id":id,"pos":reported[id]})
			continue
		if cursor+2>data.size():
			return {}
		var word := data.decode_u16(cursor)
		var tag := word>>12
		cursor += 2
		if tag>=REPORTS.size():
			return {}
		var kind: String = REPORTS[tag]
		var p := _point(word)
		if kind in ["hidden","turn"]:
			if id!=0 or p!=Vector2i.ZERO:
				return {}
			events.append({"kind":kind})
		elif kind=="hit":
			if index!=0 or cursor+12>data.size():
				return {}
			events.append({"kind":kind,"id":id,"pos":p,"turn":data.decode_s32(cursor),
				"before":data.decode_s32(cursor+4),"remaining":data.decode_s32(cursor+8)})
			cursor += 12
		else:
			if kind in ["spotted","lost"]:
				if reported.get(id)==p:
					return {}
				reported[id] = p
			events.append({"kind":kind,"id":id,"pos":p})
	if cursor!=data.size():
		return {}
	var packet := {"revision":w[1],"last_request":w[2],"rules":w[3],"team":w[4],
		"turn":w[5],"active":w[6],"paused":w[7]==1,"winner":w[9],"units":units,"events":events}
	return packet if Common.read_economy(w,packet) else {}
