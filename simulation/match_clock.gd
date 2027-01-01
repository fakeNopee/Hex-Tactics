extends RefCounted

## Monotonic milliseconds supplied by the controller. Only the authority
## decides expiry. Seat clocks are estimates between accepted snapshots.
const LIMIT := 0x3fffffff
var bank: Array[int] = [0,0]
var side := 0
var _initial: int
var _settings: Dictionary
var _since := -1
var _acted := false
var _fog: bool

func _init(settings: Dictionary,first: int,with_fog: bool = false) -> void:
	_fog = with_fog
	_settings = settings
	_initial = int(settings.seconds)*1000
	bank.fill(_initial)
	side = first

func timed() -> bool:
	return _initial>0

func remaining(seat: int,now: int) -> int:
	if _since<0 or seat!=side or bank[seat]<0:
		return bank[seat]
	return maxi(0,bank[seat]-maxi(0,now-_since))

func expired(now: int) -> bool:
	return _since>=0 and remaining(side,now)==0

func resume(now: int,round_trip: int = 0) -> void:
	if timed() and _since<0 and bank[side]>0:
		_since = now+clampi(round_trip,0,int(_settings.allowance_ms))

func hold(now: int) -> void:
	bank[side] = remaining(side,now)
	_since = -1

## Freeze at the instant of receipt. Resume only once the next input can
## be made. A subcommand consumes time but cannot earn an increment.
func accepted(now: int,kind: String,next: int) -> void:
	hold(now)
	_acted = _acted or kind!="end"
	if next==side:
		return
	if timed():
		var increment := int(_settings.increment if _acted else _settings.pass_increment)
		bank[side] = mini(_initial if _settings.capped else LIMIT,bank[side]+1000*increment)
	side = next
	_acted = false

## Only full visibility includes Blue’s time in the guest update.
func red_words() -> Array:
	return [-1 if _fog else bank[0],bank[1]]

func valid_words(words: Array,fog: bool) -> bool:
	if words.size()!=2 or not words[0] is int or not words[1] is int or words[1]<0 or words[1]>LIMIT:
		return false
	if fog and words[0]!=-1:
		return false
	for seat in range(int(fog),2):
		var value: int = words[seat]
		if value<int(timed()) or value>(_initial if _settings.capped or not timed() else LIMIT):
			return false
	return true

## The inactive bank cannot change. Gaining time requires a handoff,
## and the initial snapshot must start at the negotiated bank.
func valid_change(words: Array,first: bool,next: int) -> bool:
	if words.size()!=2 or not words[0] is int or not words[1] is int:
		return false
	if first:
		return words==red_words()
	var bonus := 1000*maxi(_settings.increment,_settings.pass_increment) if side!=next else 0
	for player in range(int(_fog),2):
		var value: int = words[player]
		if player!=side and value!=bank[player]:
			return false
		if value>bank[player]+bonus:
			return false
	return true

func sync(words: Array,next: int,now: int) -> void:
	bank[0] = words[0]
	bank[1] = words[1]
	side = next
	_since = -1
	resume(now)

func display(seat: int,now: int) -> String:
	if not timed():
		return "Unlimited"
	var seconds := ceili(remaining(seat,now)/1000.0)
	return "%d:%02d" % [floori(seconds/60.0),seconds%60]
