extends RefCounted

## Optional local samples. Keep only aggregates, never a timing trace.
var sampling := false:
	set(value):
		sampling = value
		_last_frame = 0
		_next_sample = 0
		cancel_order()
var _last_frame := 0
var _frames := 0
var _elapsed := 0
var _max_frame := 0
var _slow := 0
var _next_sample := 0
var _memory := 0
var _rtt_total := 0.0
var _rtt_peak := 0.0
var _loss := 0.0
var _samples := 0
var _submitted := -1
var _commands := 0
var _total_time := 0
var _max_time := 0

func begin_order(now: int = Time.get_ticks_usec()) -> void:
	if sampling:
		_submitted = now

func cancel_order() -> void:
	_submitted = -1

func accept_order(now: int = Time.get_ticks_usec()) -> void:
	if _submitted<0:
		return
	var cost := now-_submitted
	_commands += 1
	_total_time += cost
	_max_time = maxi(cost,_max_time)
	cancel_order()

func skip_frame() -> void:
	_last_frame = 0

## Use real frame intervals rather than simulation delta (which can be clamped).
## Return true at most once per second to sample the existing peer.
func frame(now: int = Time.get_ticks_usec()) -> bool:
	if not sampling:
		return false
	if _last_frame>0 and now>_last_frame:
		var interval := now-_last_frame
		_frames += 1
		_elapsed += interval
		_slow += int(interval>16667)
		_max_frame = maxi(_max_frame,interval)
	_last_frame = now
	if now<_next_sample:
		return false
	_next_sample = now+1000000
	_memory = maxi(_memory,OS.get_static_memory_usage())
	return true

func network(rtt_ms: float,loss_ratio: float) -> void:
	if not sampling:
		return
	_samples += 1
	_rtt_total += rtt_ms
	_rtt_peak = maxf(rtt_ms,_rtt_peak)
	_loss += loss_ratio

func summary() -> Dictionary:
	var result := {}
	if _frames:
		result.frames = _frames
		result.fps = snappedf(1000000.0*_frames/_elapsed,0.1)
		result.frame_ms = snappedf(_elapsed/1000.0/_frames,0.01)
		result.slowest_ms = snappedf(_max_frame/1000.0,0.01)
		result.over_16_67_ms = _slow
	if _memory>0:
		result.peak_static_mib = snappedf(_memory/1048576.0,0.1)
	if _commands:
		result.accepted_orders = _commands
		result.mean_order_ms = snappedf(_total_time/1000.0/_commands,0.001)
		result.max_order_ms = snappedf(_max_time/1000.0,0.001)
	if _samples:
		result.network_samples = _samples
		result.rtt_ms = snappedf(_rtt_total/_samples,0.1)
		result.peak_rtt_ms = _rtt_peak
		result.loss_percent = snappedf(_loss*100/_samples,0.001)
	return result
