extends RefCounted

## Shared editor on the same ordered match stream. No board crosses the
## connection until the guest has acknowledged the exact pair of opt-ins.
const Editor := preload("res://simulation/sandbox.gd")
const Wire := preload("res://network/sandbox_codec.gd")
const TAG := 39
enum Op { VOTE, DECLINE, PREPARE, CONSENT, REQUEST, APPLY, STALE, SEAL, PLAY }
var board: Editor
var tuning: Editor.Tuning
var wants := [false,false]
var _votes := [0,0]
var waiting := false
var pending: Array = []
var _partial := PackedInt32Array()
var _size := 0
var _tag := 0

func allowed(link: RefCounted) -> bool:
	return (link.selecting and not link.locked and not link.other_ready) or (link.live and link.view.sandbox \
		and link.view.winner<0 and link.proposal<0 and not link.surrender_pending and link.pending==0)

func vote(link: RefCounted) -> void:
	if not allowed(link) or waiting:
		return
	var seat: int = link.seat
	wants[seat] = not wants[seat]
	_votes[seat] += 1
	if link._send_setup([TAG,Op.VOTE,_votes[seat],int(wants[seat])]):
		_prepare(link)

func decline(link: RefCounted) -> void:
	var other: int = 1-link.seat
	if not waiting and wants[other] and not wants[link.seat]:
		wants[other] = false
		link._send_setup([TAG,Op.DECLINE,_votes[other]])
		link.sandbox_changed.emit("Request declined")

func _prepare(link: RefCounted) -> void:
	if link.seat==0 and wants[0] and wants[1]:
		waiting = true
		link._send_setup([TAG,Op.PREPARE,_votes[0],_votes[1]])
	link.sandbox_changed.emit("")

func clear_votes() -> void:
	wants.fill(false)
	waiting = false

func _vote_packet(link: RefCounted,w: Array) -> bool:
	var other: int = 1-link.seat
	if not link.selecting and not (link.live and link.view.sandbox and link.view.winner<0):
		return false
	match w[1]:
		Op.VOTE:
			if w.size()!=4 or w[2]!=_votes[other]+1 or w[3] not in [0,1]:
				return false
			_votes[other] = w[2]
			if link.locked or link.other_ready or link.proposal>=0 or link.surrender_pending:
				return link._send_setup([TAG,Op.DECLINE,w[2]])
			wants[other] = bool(w[3])
			if not wants[other]:
				waiting = false
			_prepare(link)
		Op.DECLINE:
			if w.size()!=3 or w[2]>_votes[link.seat]:
				return false
			if w[2]==_votes[link.seat]:
				wants[link.seat] = false
				waiting = false
				link.sandbox_changed.emit("Request declined")
		Op.PREPARE:
			if link.seat!=1 or w.size()!=4 or waiting:
				return false
			if w[3]<_votes[1] or not wants[1]:
				return true
			if not wants[0] or w.slice(2)!=_votes or not allowed(link):
				return false
			waiting = true
			link._link.test_stream = true
			return link._send_setup([TAG,Op.CONSENT,_votes[0],_votes[1]])
		Op.CONSENT:
			if link.seat!=0 or not waiting or not wants[0] or not wants[1] or w.slice(2)!=_votes or not allowed(link):
				return false
			var data := Editor.from_battle(link._authority.battle()) if link.live else Editor.new(link._selected).export_setup()
			if not send_stream(link,Wire.PUBLIC_BOARD,data):
				return false
			return _open(link,data)
		_: return false
	return true

func _open(link: RefCounted,data: PackedInt32Array) -> bool:
	if not waiting or not wants[0] or not wants[1] or not allowed(link):
		return false
	if data.size()<Editor.HEADER:
		return false
	if not link.live and (data.size()!=Editor.HEADER or data[0]!=1 or data[1]!=link.view.color_id(0) \
			or data[2]!=link._selected.terrain.budget or data[3]!=link._selected.terrain.budget or data[4]!=0 or data[5]!=0):
		return false
	if link.live and (data[0]!=link.view.turn or data[1]!=link.view.team):
		return false
	if not tuning:
		tuning = Editor.Tuning.new(link._selected)
	board = Editor.read_setup(tuning.resolve(tuning.current),data)
	if not board:
		return false
	board.tuning = tuning
	clear_votes()
	link.begin_editing()
	return true

func change(link: RefCounted,command: Array) -> String:
	if not board or waiting or not pending.is_empty():
		return "Waiting for confirmation"
	var error := board.edit(link.seat,command,false)
	if error!="":
		return error
	if link.seat==1:
		pending = command.duplicate()
		link._send_setup([TAG,Op.REQUEST,board.revision]+command)
	else:
		_apply(link,0,command)
	return ""

func _apply(link: RefCounted,actor: int,command: Array) -> bool:
	var before := board.revision
	var error := board.edit(actor,command)
	if error!="":
		return false
	if link.seat==0 and not link._send_setup([TAG,Op.APPLY,before,actor]+command):
		return false
	link.sandbox_changed.emit("")
	if board.ready[0] and board.ready[1]:
		waiting = true
		if link.seat==1 and pending.is_empty():
			return link._send_setup([TAG,Op.SEAL,board.revision]+Array(board.stamp()))
	return true

func receive(link: RefCounted,data: PackedByteArray) -> bool:
	if data.size()<12 or data.size()%4!=0:
		return false
	var w := Array(data.to_int32_array())
	if w[0]!=TAG:
		return _receive_stream(link,w)
	if not _partial.is_empty():
		return false
	if not board:
		return _vote_packet(link,w)
	match w[1]:
		Op.REQUEST:
			if link.seat!=0 or w.size()<5 or w[2]>board.revision:
				return false
			if w[2]!=board.revision:
				return link._send_setup([TAG,Op.STALE,board.revision])
			waiting = false
			return _apply(link,1,w.slice(3))
		Op.STALE:
			if link.seat!=1 or w.size()!=3 or w[2]!=board.revision or pending.is_empty():
				return false
			pending.clear()
			link.sandbox_changed.emit("Board changed. Try that edit again.")
		Op.APPLY:
			if link.seat!=1 or w.size()<6 or w[2]!=board.revision or w[3] not in [0,1]:
				return false
			if w[3]==1:
				if pending.is_empty() or w.slice(4)!=pending:
					return false
				pending.clear()
			waiting = false
			return _apply(link,w[3],w.slice(4))
		Op.SEAL,Op.PLAY:
			if not waiting or not pending.is_empty() or not board.ready[0] or not board.ready[1] \
					or w[1]!=(Op.SEAL if link.seat==0 else Op.PLAY) or w[2]!=board.revision or w.slice(3)!=Array(board.stamp()):
				return false
			var agreed: Editor = Editor.read_setup(board.config,board.export_setup())
			if not agreed:
				return false
			if link.seat==0 and not link._send_setup([TAG,Op.PLAY,board.revision]+Array(board.stamp())):
				return false
			waiting = false
			board = null
			link.start_test(agreed)
		_: return false
	return true

static func send_stream(link: RefCounted,tag: int,words: PackedInt32Array) -> bool:
	for offset in range(0,words.size(),Wire.CHUNK):
		if not link._send_setup([tag,words.size(),offset]+Array(words.slice(offset,offset+Wire.CHUNK))):
			return false
	return true

func _receive_stream(link: RefCounted,w: Array) -> bool:
	if link.seat!=1 or board:
		return false
	var layout: bool = w[0]==Wire.PUBLIC_BOARD
	if layout:
		if not waiting or not wants[0] or not wants[1]:
			return false
	elif w[0]!=Wire.TEST_VIEW or not link.live or not link.view.sandbox or link.view.winner>=0:
		return false
	# At most a carrier and passenger per cell. Results also cover dead
	# slots, a shell trail or a full observation batch for each move step.
	var limit: int = Editor.HEADER+2*Editor.WIDTH*link.view.cells.size() if layout else 4096+64*link.view.units.size()
	if w[1]<=0 or w[1]>limit or w[2]!=_partial.size() or w.size()!=3+mini(Wire.CHUNK,w[1]-w[2]):
		return false
	if w[2]==0:
		_size = w[1]
		_tag = w[0]
	if w[1]!=_size or w[0]!=_tag:
		return false
	_partial.append_array(PackedInt32Array(w.slice(3)))
	if _partial.size()==_size:
		var words := _partial
		_partial = PackedInt32Array()
		if layout:
			return _open(link,words)
		var frame := Wire.new().decode(words,link.view,link.fog)
		if frame.is_empty() or (link.view.team==1 and link.pending==0):
			return false
		link._accept(frame)
	return true
