extends RefCounted

## Protocol 56. Disclosed ordinals refer to the filtered mask only.
## Up to 132 units at 8 bytes plus 804 step/spotted/lost events fit in
## 84+80+1056+2412 bytes. Only non-movement orders use extended tags.
const Common := preload("res://network/drill_codec.gd")
const SNAPSHOT := 6
const HEADER := Common.HEADER
const CLOCK := 8
const LAST := 7
const DEAD := 8
const RIDER := 15
const ESCAPE := 3
const REPORTS := ["step","spotted","lost","turned","hidden","turn","hit","purchased","board","unload","exit","shell","control"]
const MAX_REPORTS := 12*(1+66)
const SLOT_COUNTS := [8,572]
const MAX_DISCLOSED := 132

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
			var last := Common._hex(piece.last)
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
		var pos := Common._hex(piece.pos)
		var left: int = piece.get("left",0)
		var ready: int = piece.get("primary_ready",0)
		if pos<0 or piece.hp<1 or piece.hp>15 or piece.facing<0 or piece.facing>5 \
				or left<0 or left>15 or ready<0 or ready>2147483647:
			return PackedByteArray()
		data.resize(at+3+int(mine)+(4 if ready else 0))
		data[at] = (piece.hp<<4)|(piece.facing+1)|(CLOCK if ready else 0)
		data.encode_u16(at+1,pos)
		if mine:
			data[at+3] = left
		if ready:
			data.encode_s32(at+4,ready)
	for event: Dictionary in packet.events:
		var tag := REPORTS.find(event.kind)
		var id: int = index[event.id] if event.has("id") else 0
		var p: Vector2i = event.get("pos",Vector2i.ZERO)
		if event.kind=="shell":
			var words_for_shell := Common.shell_words(event)
			if words_for_shell.is_empty() or words_for_shell.size()*4>Common.MAX_RESULT:
				return PackedByteArray()
			var length := words_for_shell.size()
			data.append_array(PackedByteArray([0,length&255,(ESCAPE<<6)|(length>>8),tag]))
			data.append_array(Common._pack(words_for_shell))
			continue
		var hit: bool = event.kind=="hit"
		if tag<0 or id<0 or id>=count or event.size()!=(1 if event.kind in ["hidden","turn","control"] else (6 if hit else 3)):
			return PackedByteArray()
		var coords := Common._hex(p)
		if coords<0:
			return PackedByteArray()
		data.append(id)
		data.append(coords&255)
		data.append((mini(tag,ESCAPE)<<6)|(coords>>8))
		if tag>=ESCAPE:
			data.append(tag)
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
		if cursor+2>data.size():
			return {}
		var word := data.decode_u16(cursor)
		cursor += 2
		if word>=Common.GRID_SIZE:
			return {}
		if tag==LAST:
			if mine or hp!=0 or cursor+4>data.size() or data.decode_s32(cursor)<0:
				return {}
			units[id] = {"last":Common._point(word),"age":data.decode_s32(cursor)}
			cursor += 4
			continue
		var facing := (tag&7)-1
		var extended := (tag&CLOCK)!=0
		if hp==0 or facing<0 or facing>5 or (extended and not mine):
			return {}
		var item := {"pos":Common._point(word),"facing":facing,"hp":hp}
		if mine:
			if cursor>=data.size() or data[cursor]>15:
				return {}
			item.left = data[cursor]
			cursor += 1
			if extended:
				if cursor+4>data.size() or data.decode_s32(cursor)<=0:
					return {}
				item.primary_ready = data.decode_s32(cursor)
				cursor += 4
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
		var tag := word>>14
		cursor += 2
		if tag==ESCAPE:
			if cursor>=data.size() or data[cursor]<ESCAPE or data[cursor]>=REPORTS.size():
				return {}
			tag = data[cursor]
			cursor += 1
		var kind: String = REPORTS[tag]
		if kind!="shell" and (word&Common.POS_MASK)>=Common.GRID_SIZE:
			return {}
		var p := Common._point(word)
		if kind=="shell":
			var size := word&Common.POS_MASK
			if ordinal!=0 or index!=0 or size>4+Common.Blast.MAX_TRAIL+Common.Blast.MAX_HITS or cursor+size*4>data.size():
				return {}
			var payload := PackedInt32Array()
			for i in size:
				payload.append(data.decode_s32(cursor))
				cursor += 4
			var report := Common.read_shell(payload,count)
			if report.is_empty():
				return {}
			events.append(report)
		elif kind in ["hidden","turn","control"]:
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
