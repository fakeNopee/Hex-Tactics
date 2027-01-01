extends RefCounted

## Protocol 36. Byte ordinals address up to 132 disclosed pieces in the
## sorted public mask. Each report carries its own position. Even allowing
## seven bytes per piece plus 804 movement reports gives 96+80+924+2412
## bytes, within four reliable chunks. Hidden slots never carry payloads.
const Common := preload("res://network/drill_codec.gd")
const SNAPSHOT := 6
const HEADER := Common.HEADER
const CLOCK := 8
const LAST := 7
const DEAD := 8
const RIDER := 15
const REPORTS := ["step","turned","spotted","lost","hidden","turn","hit","purchased","board","unload","exit","shell"]
const MAX_REPORTS := 12*(1+66)
const SLOT_COUNTS := [8,572]
const MAX_DISCLOSED := 132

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
	var mask := Common.masks(count)
	for id in count:
		if not packet.units[id].is_empty():
			Common.mark(mask,id)
	# A last sighting can be cleared later during the same move.
	for event: Dictionary in packet.events:
		if event.has("id"):
			if event.id<0 or event.id>=count:
				return PackedByteArray()
			Common.mark(mask,event.id)
	words.append_array(mask)
	var data := Common._pack(words)
	if data.is_empty():
		return data
	var index := {}
	for id in count:
		if not Common.present(mask,id):
			continue
		if index.size()>=MAX_DISCLOSED:
			return PackedByteArray()
		index[id] = index.size()
		var piece: Dictionary = packet.units[id]
		var mine := (id>=4 and id<8) or id>=8+((count-8)>>1)
		if piece.is_empty() or piece=={"hp":0}:
			data.append(0 if piece.is_empty() else DEAD)
			continue
		var at := data.size()
		if piece.has("aboard"):
			var clock: int = piece.get("primary_ready",0)
			if not mine or not piece.has("hp") or piece.hp<=0 or piece.hp>15 or piece.aboard<0 \
					or piece.aboard>=count or clock<0 or piece.size()!=2+int(clock>0):
				return PackedByteArray()
			data.resize(at+(7 if clock else 3))
			data[at] = (piece.hp<<4)|RIDER
			data.encode_u16(at+1,piece.aboard|(int(clock>0)<<15))
			if clock:
				data.encode_s32(at+3,clock)
			continue
		if piece.has("last") and not mine and piece.size()==2:
			var last := _coords(piece.last)
			if last<0 or piece.age<0 or piece.age>2147483647:
				return PackedByteArray()
			data.resize(at+7)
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
		data.resize(at+(7 if ready else 3))
		data[at] = (piece.hp<<4)|(piece.facing+1)|(CLOCK if ready else 0)
		data.encode_u16(at+1,pos|(left<<12))
		if ready:
			data.encode_s32(at+3,ready)
	for event: Dictionary in packet.events:
		var tag := REPORTS.find(event.kind)
		var id: int = index[event.id] if event.has("id") else 0
		var p: Vector2i = event.get("pos",Vector2i.ZERO)
		if event.kind=="shell":
			var words_for_shell := Common.shell_words(event)
			if words_for_shell.is_empty() or words_for_shell.size()>255:
				return PackedByteArray()
			data.append_array(PackedByteArray([0,words_for_shell.size(),tag<<4]))
			data.append_array(Common._pack(words_for_shell))
			continue
		var hit: bool = event.kind=="hit"
		if tag<0 or id<0 or id>=count or event.size()!=(1 if event.kind in ["hidden","turn"] else (6 if hit else 3)):
			return PackedByteArray()
		var coords := _coords(p)
		if coords<0:
			return PackedByteArray()
		data.append(id)
		data.append(coords&255)
		data.append((tag<<4)|(coords>>8))
		if hit:
			data.append_array(Common._pack([event.turn,event.before,event.remaining]))
	return data if data.size()<=Common.MAX_RESULT else PackedByteArray()

static func decode(data: PackedByteArray, receiving_host: bool, roster: Array) -> Dictionary:
	if roster.size() not in [4,9] or data.size()<12 or data.size()>Common.MAX_RESULT:
		return {}
	if receiving_host or data.decode_s32(0)==Common.REJECTION:
		return Common.decode(data,receiving_host,roster)
	var slots := Common.Reserves.new(roster)
	var count := slots.types.size()
	var mask := Common.masks(count)
	var cursor := (HEADER+mask.size())*4
	if count not in SLOT_COUNTS or data.decode_s32(0)!=SNAPSHOT or data.size()<cursor:
		return {}
	var w := PackedInt32Array()
	for i in HEADER+mask.size():
		w.append(data.decode_s32(i*4))
	if not Common.read_masks(w,count,mask) or w[1]<0 or w[2]<0 or w[7] not in [0,1] or w[8]<0 or w[8]>MAX_REPORTS or w[9] not in [-1,0,1,Common.Reserves.Deck.DRAW]:
		return {}
	var units: Array[Dictionary] = []
	var ids: Array[int] = []
	var empty := {}
	for id in count:
		units.append({})
		if not Common.present(mask,id):
			continue
		if cursor>=data.size() or ids.size()>=MAX_DISCLOSED:
			return {}
		ids.append(id)
		var tag := data[cursor]&15
		var hp := data[cursor]>>4
		var mine := slots.sides[id]==1
		cursor += 1
		if tag in [0,DEAD]:
			if hp!=0:
				return {}
			if tag==DEAD:
				units[id] = {"hp":0}
			elif not mask.is_empty():
				empty[id] = true
			continue
		if tag==RIDER:
			if not mine or hp==0 or cursor+2>data.size():
				return {}
			var packed := data.decode_u16(cursor)
			cursor += 2
			var carrier := packed&0x7fff
			if carrier>=count:
				return {}
			units[id] = {"aboard":carrier,"hp":hp}
			if packed>>15:
				if cursor+4>data.size() or data.decode_s32(cursor)<=0:
					return {}
				units[id].primary_ready = data.decode_s32(cursor)
				cursor += 4
			continue
		var extended := tag==LAST or (tag&CLOCK)!=0
		if cursor+(6 if extended else 2)>data.size():
			return {}
		var word := data.decode_u16(cursor)
		var left := word>>12
		var clock := data.decode_s32(cursor+2) if extended else 0
		cursor += 6 if extended else 2
		if tag==LAST:
			if mine or hp!=0 or left!=0 or clock<0:
				return {}
			units[id] = {"last":_point(word),"age":clock}
			continue
		var facing := (tag&7)-1
		if hp==0 or facing<0 or facing>5 or (extended and clock<=0) or (not mine and (left!=0 or extended)):
			return {}
		var item := {"pos":_point(word),"facing":facing,"hp":hp}
		if mine:
			item.left = left
			if extended:
				item.primary_ready = clock
		units[id] = item
	var events: Array[Dictionary] = []
	for index in w[8]:
		if cursor>=data.size():
			return {}
		var ordinal := data[cursor]
		cursor += 1
		if ordinal>=ids.size():
			return {}
		var id := ids[ordinal]
		if cursor+2>data.size():
			return {}
		var word := data.decode_u16(cursor)
		var tag := word>>12
		cursor += 2
		if tag>=REPORTS.size():
			return {}
		var kind: String = REPORTS[tag]
		var p := _point(word)
		if kind=="shell":
			var size := word&4095
			if ordinal!=0 or index!=0 or size>255 or cursor+size*4>data.size():
				return {}
			var payload := PackedInt32Array()
			for i in size:
				payload.append(data.decode_s32(cursor))
				cursor += 4
			var report := Common.read_shell(payload,count)
			if report.is_empty():
				return {}
			events.append(report)
		elif kind in ["hidden","turn"]:
			if ordinal!=0 or p!=Vector2i.ZERO:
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
				empty.erase(id)
			events.append({"kind":kind,"id":id,"pos":p})
	if cursor!=data.size() or not empty.is_empty():
		return {}
	var packet := {"revision":w[1],"last_request":w[2],"rules":w[3],"team":w[4],
		"turn":w[5],"active":w[6],"paused":w[7]==1,"winner":w[9],"units":units,"events":events}
	return packet if Common.read_economy(w,packet) else {}
