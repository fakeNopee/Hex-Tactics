extends RefCounted

## Only public lobby information. Seats are supplied by the session, never
## by the sender. Replay a split decision by supplying the same coin result.
enum Change { HOVER, SELECT, LOCK }
var hovered: Array[int] = [-1,-1]
var selected: Array[int] = [-1,-1]
var locked: Array[bool] = [false,false]
var winner := -1
var count: int
var locations: bool

func _init(options: int,choosing_locations: bool = false) -> void:
	count = options
	locations = choosing_locations

func apply(side: int,change: int,index: int) -> bool:
	if side not in [0,1] or winner!=-1 or locked[side] or index>=count:
		return false
	match change:
		Change.HOVER:
			if index < -1:
				return false
			hovered[side] = index
		Change.SELECT:
			if index<0:
				return false
			selected[side] = index
		Change.LOCK:
			if index<0 or index!=selected[side]:
				return false
			locked[side] = true
			hovered[side] = -1
		_:
			return false
	return true

func needs_coin() -> bool:
	return (selected[0]==selected[1]) if locations else (selected[0]!=selected[1])

## A map result names the map. A location result names the host's start.
## On a disputed start, the loser takes the opposite location.
func decision(coin: int) -> int:
	if not needs_coin() or coin==0:
		return selected[0]
	return 1-selected[1] if locations else selected[1]

func resolve(index: int) -> bool:
	if winner!=-1 or not locked[0] or not locked[1] or index not in [decision(0),decision(1)]:
		return false
	winner = index
	return true
