extends RefCounted

## Project a world-space flight each frame so panning, tilt and zoom can
## change while the effect plays. This never delays damage resolution.
const Field := preload("res://view/field.gd")
const Shell := preload("res://simulation/howitzer.gd")
const Rules := Shell.Rules
const DURATION := 0.85
const LIFETIME := 3.2
const HOT := Color("fff7cf")
const FIRE := Color("ffac46")
const SMOKE := Color("f5e8ca")
const SHADE := Color("543323")

static func point(start: Vector3,end: Vector3,steps: int,t: float) -> Vector3:
	return start.lerp(end,t)+Vector3.UP*Field.RISE*Shell.rise(steps,t)

static func full_path(field: Field,origin: Vector2i,dest: Vector2i,facing: int) -> PackedVector3Array:
	var start := field.anchor(origin)+Field.muzzle(facing)
	var end := field.anchor(dest)
	var steps := Rules.distance(origin,dest)
	var curve := PackedVector3Array()
	for i in 97:
		curve.append(point(start,end,steps,i/96.0))
	return curve

static func segments(field: Field,game: Rules,shot: Dictionary) -> Array[PackedVector3Array]:
	var result: Array[PackedVector3Array] = []
	if shot.trail.is_empty():
		return result
	if not shot.has("sky"):
		var origin: Vector2i = shot.trail[0]
		var gun := game.units[game.occupied[origin]]
		result.append(full_path(field,origin,shot.pos,gun.facing))
		return result

	# A filtered arc can start or stop in midair. Only interpolate within
	# each observed span. Never stretch a short glimpse into a new parabola.
	for i in shot.trail.size():
		var sample: int = shot.sky[i]
		var p: Vector2i = shot.trail[i]
		if i==0 or sample&Shell.BREAK:
			result.append(PackedVector3Array())
		var at := field.anchor(p)
		if p!=shot.pos:
			var middle := ((sample&~Shell.BREAK)-0.5)*Shell.BAND
			at.y = (middle-1.0)*Field.RISE
		result.back().append(at)
	# Soften the hex staircase without borrowing points across a gap.
	for span in result:
		var raw := span.duplicate()
		for i in range(1,span.size()-1):
			span[i] = (raw[i-1]+2.0*raw[i]+raw[i+1])*0.25
	return result

static func _spark(canvas: CanvasItem,at: Vector2,radius: float,amount: float) -> void:
	canvas.draw_circle(at,radius*2.7,Color(FIRE,0.12*amount),true,-1,true)
	canvas.draw_circle(at,radius*1.6,Color(FIRE,0.52*amount),true,-1,true)
	canvas.draw_circle(at,radius,Color(HOT,amount),true,-1,true)

static func draw(canvas: CanvasItem,cam: Camera3D,paths: Array[PackedVector3Array],elapsed: float,full: bool) -> void:
	var count := 0
	for span in paths:
		count += span.size()
	var cursor := clampf(elapsed/DURATION,0,1)*maxi(count-1,1)
	var fade := clampf(LIFETIME-elapsed,0,1)
	var index := 0
	for span in paths:
		if cursor<index:
			break
		var prev := cam.unproject_position(span[0])
		if full and elapsed<0.14:
			_spark(canvas,prev,7.0,1.0-elapsed/0.14)
		if span.size()==1:
			_spark(canvas,prev,2.7,fade)
		for i in range(1,span.size()):
			var f := cursor-index-i+1
			if f<0:
				break
			var at := cam.unproject_position(span[i])
			var tip := prev.lerp(at,minf(1.0,f))
			var age := (f-1.0)/maxi(1,count-1)+maxf(0,elapsed-DURATION)
			var heat := clampf(1.0-age*6.5,0,1)
			var color := SMOKE.lerp(FIRE,heat)
			canvas.draw_line(prev,tip,Color(SHADE,0.36*fade),3.8,true)
			canvas.draw_line(prev,tip,Color(color,(0.53+0.4*heat)*fade),1.6+heat,true)
			if f<1.0:
				canvas.draw_line(tip.lerp(prev,0.65),tip,HOT,2.0,true)
				_spark(canvas,tip,3.2,1.0)
			prev = at
		index += span.size()

static func impact(canvas: CanvasItem,at: Vector2,age: float) -> void:
	var t := clampf(age/0.54,0,1)
	if t>=1:
		return
	var burst := 1.0-(1.0-t)*(1.0-t)
	_spark(canvas,at,5.0+10.0*burst,1.0-burst)
	canvas.draw_arc(at,4+31*burst,0,TAU,48,Color(HOT,0.86*(1-t)),2.5,true)
	for i in 12:
		var dir := Vector2.RIGHT.rotated(i*2.4)
		var offset := dir*(14+(i*11)%23)*burst
		canvas.draw_line(at+offset*burst,at+offset,Color(FIRE,1.0-t),2,true)
