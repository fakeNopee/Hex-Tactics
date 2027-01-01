extends RefCounted

## One public setup on the ordered connection. The guest verifies the
## offered geometry before either player can send votes. No deck data here.
const Vote := preload("res://simulation/map_vote.gd")
const Host := preload("res://simulation/drill_host.gd")
const Balance := preload("res://simulation/balance.gd")
const Rules := Host.MatchState
const POOL := 33
const VERIFIED := 34
const CHANGE := 35
const RESULT := 36
const VALUES := 37
const ACCEPT_MAP := 43
const MAP_BLOCK := 44
const CUSTOM := 8
const Store := preload("res://map_store.gd")
const BLOCK := 1000
enum Stage { WAIT, VERIFY, MAP, SIDE, ASSIGNED, OFFERED, SENDING, RECEIVING }
var custom: Dictionary = {}
var size := 0
var dimensions := Vector2i.ZERO
var offset := 0
var _bytes := PackedByteArray()
var _expected := PackedInt32Array()
var _fog := false
var _next_block := 0
var stage := Stage.WAIT
var seat: int
var maps: Array[Balance] = []
var pool := 0
var map_vote := Vote.new(Rules.MAPS.size())
var side_vote := Vote.new(2,true)
var vote := map_vote
var error := "Invalid map selection"
var proposal := PackedInt32Array()
var _send: Callable
var _coin: Callable
var _sent_hover := -1
var _sent_pick := -1
var _next_update := 0

func _init(side: int,send: Callable,coin: Callable) -> void:
	seat = side
	_send = send
	_coin = coin

static func all_maps() -> int:
	return (1<<Rules.MAPS.size())-1

func open(current: Balance,fog: bool,mask: int) -> bool:
	if stage!=Stage.WAIT or mask<1 or mask>(all_maps()|CUSTOM):
		return false
	pool = mask
	for title: String in Rules.MAPS:
		if (mask&(1<<maps.size()))==0:
			maps.append(null)
			continue
		var preset := current
		if current.fixture.terrain.name!=title:
			var data := Rules.map_fixture(title)
			preset = Balance.new(Host.settings(fog,true,data) if not data.is_empty() else {})
		if not preset.error.is_empty():
			error = "Check settings for "+title
			return false
		maps.append(preset)
	if mask&CUSTOM:
		_fog = fog
		map_vote.count += 1
		if seat==0:
			var draft := Store.Layout.new()
			if not draft.decode(custom) or not _install(draft):
				error = "Check your custom map before hosting."
				return false
			_bytes = Store.encode(draft)
			size = _bytes.size()
			dimensions = Vector2i(draft.width,draft.height)
			if size>Store.MAX_BYTES:
				return false
	stage = Stage.VERIFY
	return seat==1 or _send.call(_manifest())

func _install(draft: Store.Layout) -> bool:
	var checked := Store.validate(draft)
	if checked.error!="":
		error = checked.error
		return false
	var preset := Balance.new(Host.settings(_fog,true,checked.settings))
	if preset.error!="":
		return false
	maps.append(preset)
	return true

func accept() -> bool:
	if seat!=1 or stage!=Stage.OFFERED:
		return false
	stage = Stage.RECEIVING
	return _send.call([ACCEPT_MAP,pool])

func _block() -> bool:
	var part := _bytes.slice(offset,mini(size,offset+BLOCK))
	var length := part.size()
	part.resize((length+3)&~3)
	var words := [MAP_BLOCK,offset]+Array(part.to_int32_array())
	offset += length
	if offset==size:
		stage = Stage.VERIFY
		_bytes.clear()
	return _send.call(words)

func _receive_block(w: PackedInt32Array) -> bool:
	if seat!=1 or stage!=Stage.RECEIVING or w.size()<3 or w[1]!=offset:
		return false
	var length := mini(BLOCK,size-offset)
	var part := w.slice(2).to_byte_array()
	if part.size()!=((length+3)&~3):
		return false
	for i in range(length,part.size()):
		if part[i]!=0:
			return false
	_bytes.append_array(part.slice(0,length))
	offset += length
	if offset<size:
		return true
	var draft := Store.parse(_bytes)
	_bytes.clear()
	if not draft or Vector2i(draft.width,draft.height)!=dimensions or not _install(draft):
		error = "Invalid custom map"
		return false
	if _expected!=PackedInt32Array(_manifest()):
		error = "Custom map or rules differ"
		return false
	stage = Stage.MAP
	return _send.call([VERIFIED,pool])

func included(index: int) -> bool:
	return index>=0 and index<maps.size() and (pool&(1<<index))!=0

func _manifest() -> Array:
	var words := [POOL,pool]
	for i in maps.size():
		if included(i):
			words.append_array(Array(maps[i].fingerprint.hex_decode().to_int32_array()))
	if pool&CUSTOM and maps.size()>Rules.MAPS.size():
		words.append_array([size,dimensions.x,dimensions.y])
	return words

func _valid_option(index: int) -> bool:
	return included(index) if stage==Stage.MAP else index in [0,1]

func choosing() -> bool:
	return stage in [Stage.MAP,Stage.SIDE]

func change(kind: int,index: int,now: int) -> bool:
	if not choosing() or (not _valid_option(index) and not (kind==Vote.Change.HOVER and index==-1)):
		return false
	if not vote.apply(seat,kind,index):
		return false
	if kind==Vote.Change.LOCK:
		# Flush the last pick before locking. Discard any queued hover.
		if not _send_pick() or not _send.call([CHANGE,stage,kind,index]):
			return false
		return _decide()
	flush(now)
	return true

func _send_pick() -> bool:
	if _sent_pick==vote.selected[seat]:
		return true
	_sent_pick = vote.selected[seat]
	return _send.call([CHANGE,stage,Vote.Change.SELECT,_sent_pick])

## Coalesce cursor motion and repeated selection changes so even rapid
## movement stays below the existing online traffic bound. Locks are immediate.
func flush(now: int) -> void:
	if stage==Stage.SENDING and now>=_next_block:
		# Stay below the relay's datagram budget with room for acknowledgments.
		_next_block = now+22
		_block()
		return
	if not choosing() or vote.locked[seat] or now<_next_update:
		return
	if _sent_hover==vote.hovered[seat] and _sent_pick==vote.selected[seat]:
		return
	_next_update = now+160
	if _send_pick() and _sent_hover!=vote.hovered[seat]:
		_sent_hover = vote.hovered[seat]
		_send.call([CHANGE,stage,Vote.Change.HOVER,_sent_hover])

func _decide() -> bool:
	if seat!=0 or not vote.locked[0] or not vote.locked[1]:
		return true
	var winner := vote.decision(_coin.call() if vote.needs_coin() else 0)
	return _send.call([RESULT,stage,vote.selected[0],vote.selected[1],winner]) and _advance(winner)

func _advance(winner: int) -> bool:
	if not vote.resolve(winner):
		return false
	if stage==Stage.MAP:
		stage = Stage.SIDE
		vote = side_vote
		_sent_pick = -1
		_sent_hover = -1
		_next_update = 0
	else:
		stage = Stage.ASSIGNED
		if seat==1:
			var words := [VALUES,map_vote.winner,side_vote.winner]
			words.append_array(Array(maps[map_vote.winner].values))
			return _send.call(words)
	return true

func receive(data: PackedByteArray) -> bool:
	if data.size()<4 or data.size()%4!=0:
		return false
	var w := data.to_int32_array()
	match w[0]:
		POOL:
			if seat!=1 or stage!=Stage.VERIFY or w.size()<2 or w[1]!=pool:
				return false
			if pool&CUSTOM:
				var prefix := PackedInt32Array(_manifest())
				if w.size()!=prefix.size()+11 or w.slice(0,prefix.size())!=prefix:
					return false
				size = w[-3]
				dimensions = Vector2i(w[-2],w[-1])
				if size<=0 or size>Store.MAX_BYTES or dimensions.x<15 or dimensions.x>150 or dimensions.y<11 or dimensions.y>90:
					return false
				_expected = w
				stage = Stage.OFFERED
				return true
			if w!=PackedInt32Array(_manifest()):
				error = "Map files differ"
				return false
			stage = Stage.MAP
			return _send.call([VERIFIED,pool])
		ACCEPT_MAP:
			if seat!=0 or stage!=Stage.VERIFY or size==0 or offset!=0 or w.size()!=2 or w[1]!=pool:
				return false
			stage = Stage.SENDING
			return true
		MAP_BLOCK:
			return _receive_block(w)
		VERIFIED:
			if seat!=0 or stage!=Stage.VERIFY or offset!=size or w.size()!=2 or w[1]!=pool:
				return false
			stage = Stage.MAP
			return true
		CHANGE:
			if not choosing() or w.size()!=4 or w[1]!=stage:
				return false
			if not _valid_option(w[3]) and not (w[2]==Vote.Change.HOVER and w[3]==-1):
				return false
			return vote.apply(1-seat,w[2],w[3]) and _decide()
		RESULT:
			if seat!=1 or not choosing() or w.size()!=5 or w[1]!=stage or w[2]!=vote.selected[0] or w[3]!=vote.selected[1]:
				return false
			return _advance(w[4])
		VALUES:
			if seat!=0 or stage!=Stage.ASSIGNED or w.size()<3 or w[1]!=map_vote.winner or w[2]!=side_vote.winner:
				return false
			var settings := w.slice(3)
			if not maps[map_vote.winner].valid(settings):
				return false
			proposal = settings
			return true
	return false
