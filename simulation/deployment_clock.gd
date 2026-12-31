extends RefCounted

## Monotonic time is supplied by the authority. Never consult a client clock.
const START := 90000
const HOLD := 10000
var remaining := START
var mask := 0
var _last: int

func _init(now: int) -> void:
	_last = now

func advance(now: int) -> void:
	if locked() or now<=_last:
		return
	remaining = maxi(HOLD if mask==0 else 0,remaining-(now-_last))
	_last = now

func set_ready(side: int,value: bool) -> void:
	if locked():
		return
	if value:
		mask |= 1<<side
	else:
		mask &= ~(1<<side)
	if mask==0:
		remaining = maxi(HOLD,remaining)

func seconds() -> int:
	return ceili(remaining/1000.0) if mask!=0 else -1

func locked() -> bool:
	return mask==3 or remaining==0
