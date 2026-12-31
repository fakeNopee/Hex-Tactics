extends Node3D

const Rules := preload("res://simulation/match.gd")
const Session := preload("res://network/drill_session.gd")
const Route := Session.Link.Route
const Field := preload("res://view/field.gd")
const Overlay := preload("res://view/hud.gd")
var game := Rules.new()
var field := Field.new()
var cam := Camera3D.new()
var hud := Overlay.new()
var center := Vector3.ZERO
var yaw := 0.0
var tilt := 58.0
var zoom := 16.0
var selected := 0
var reachable: Dictionary = {}
var route: Array[Vector2i] = []
var review: Dictionary = {}
var reverse := false
var rotate_mode := false
var facing := -1
var swapping := -1
var hover := Rules.NONE
var sight_mode := false
var sight_from := Rules.NONE
var sight_pin := Rules.NONE
var sight: Rules.Terrain.Trace
var observer := 0
var vision: Dictionary[Vector2i,bool] = {}
var dragging := false
var start_pixel := Vector2.ZERO
var previous_hex := Rules.NONE
var pending_repeat := false
var message := ""
var help := false
var diagnostics := false
var held_reverse := false

var session: Session
var local_game: Rules
var local_selection := -1
var entering_code := false
var join_code := ""
var copied_invite := false
var online_seat := -1
var online_value := ""
var online_address := ""
var online_error := ""
var host_address := ""
var invite_seconds := 0

func _ready() -> void:
	add_child(field)
	field.build(game)
	_prepare_vision()
	var env := Environment.new()
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color.WHITE
	env.ambient_light_energy = 0.30
	cam.environment = env
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	# Center the shadow slices on the board, 90 units from the camera.
	# Even from the far corner at minimum tilt the full map fits this range.
	cam.near = 20.0
	cam.far = 160.0
	add_child(cam)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-42,-128,0)
	sun.light_energy = 0.50
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = cam.far
	sun.directional_shadow_split_1 = 0.26
	sun.directional_shadow_split_2 = 0.42
	sun.directional_shadow_split_3 = 0.58
	sun.shadow_bias = 0.045
	sun.shadow_normal_bias = 1.2
	sun.shadow_blur = 0.60
	sun.shadow_opacity = 0.80
	add_child(sun)
	var canvas := CanvasLayer.new()
	add_child(canvas)
	canvas.add_child(hud)
	hud.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	hud.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud.host = self
	get_viewport().size_changed.connect(update_camera)
	reset_camera()
	refresh()
	var args := OS.get_cmdline_user_args()
	var address := OS.get_environment("HEX_PLAYIT_ADDRESS")
	OS.unset_environment("HEX_PLAYIT_ADDRESS")
	if Route.valid_endpoint(address):
		host_address = address
		action("Host Online")
		return
	if "--host" in args or "--join" in args:
		var code := OS.get_environment("HEX_DRILL_INVITE")
		OS.unset_environment("HEX_DRILL_INVITE")
		if code.is_empty():
			action("Host" if "--host" in args else "Join")
		else:
			start_session(0 if "--host" in args else 1,code)

func _exit_tree() -> void:
	if session:
		session.close()

func start_session(seat: int, code: String, secure: bool = false, online: bool = false) -> void:
	if session:
		return
	copied_invite = false
	_clear_online()
	local_game = game
	local_selection = selected
	entering_code = false
	join_code = ""
	help = true
	choose(-1)
	session = Session.new(seat)
	session.updated.connect(_on_snapshot)
	session.rejected.connect(_on_rejected)
	session.stopped.connect(_on_stopped)
	if online:
		session.start_online(code)
	else:
		session.start(code,Session.Link.DTLS_PORT if secure else Session.PORT,secure)

func _clear_online() -> void:
	online_seat = -1
	online_address = ""
	online_value = ""
	online_error = ""
	invite_seconds = 0

## The confirmation screen never draws a seat secret or initiates DNS.
func preview_online(value: String) -> void:
	online_value = ""
	online_address = ""
	online_error = ""
	if online_seat == 0:
		var address := value.strip_edges().to_lower()
		if not Route.valid_endpoint(address):
			online_error = "Paste the playit hostname and port, without a URL prefix."
			return
		online_address = address
		online_value = address
	elif online_seat == 1:
		var invite := value.strip_edges()
		online_address = Route.preview(invite)
		if online_address.is_empty():
			online_error = "Copy the complete online invitation from your host."
			return
		online_value = invite

func _replace_board(state: Rules) -> void:
	set_sight(false)
	game = state
	field.queue_free()
	field = Field.new()
	add_child(field)
	field.build(game)
	field.set_tilt(tilt)
	_prepare_vision()
	hud.markers.clear()
	hover = Rules.NONE

func _on_snapshot() -> void:
	if session.view.revision == 0:
		_replace_board(session.view)
		help = false
		DisplayServer.window_set_title("Hex Tactics  /  " + ("Blue host" if session.seat == 0 else "Red guest"))
	if game.team != session.seat:
		choose(-1)
	elif game.active >= 0:
		choose(game.active)
		message = "Order complete   /   Continue or end turn"
	else:
		choose(game.team*game.config.roster.size())

func _on_rejected(reason: String) -> void:
	cancel()
	message = reason

func _on_stopped(reason: String) -> void:
	set_sight(false)
	choose(-1)
	message = reason
	help = true

func leave_session() -> void:
	var remind := session.online and session.seat == 0
	session.close()
	session = null
	if game != local_game:
		_replace_board(local_game)
	local_game = null
	help = false
	choose(local_selection)
	if remind:
		message = "Host closed. Disable the playit tunnel."
	DisplayServer.window_set_title("Hex Tactics")

func input_enabled() -> bool:
	return not session or (session.live and session.pending == 0 and session.seat == game.team)

func reset_camera() -> void:
	center = Vector3.ZERO
	yaw = 0.0
	tilt = 58.0
	zoom = 16.0
	update_camera()

func update_camera() -> void:
	center.x = clampf(center.x,-game.width*0.84,game.width*0.84)
	center.z = clampf(center.z,-game.height*0.74,game.height*0.74)
	# Keep both flanks in the home view when the two windows are tiled.
	var size := get_viewport().get_visible_rect().size
	if size.x > 0 and size.y > 0:
		cam.size = zoom*maxf(1.0,1.6/size.aspect())
	cam.rotation = Vector3(-deg_to_rad(tilt),yaw,0)
	cam.position = center+cam.basis.z*90.0
	field.set_tilt(tilt)
	if sight_mode:
		var pixel := hud.get_local_mouse_position()
		hover = Rules.NONE if hud.blocked(pixel) else pick(pixel)
		update_sight()
	hud.queue_redraw()

func ground(pixel: Vector2) -> Vector3:
	var d := cam.project_ray_normal(pixel)
	var at := cam.project_ray_origin(pixel)
	return at-d*(at.y/d.y)

func pick(pixel: Vector2) -> Vector2i:
	return field.pick(cam.project_ray_origin(pixel),cam.project_ray_normal(pixel))

func _prepare_vision() -> void:
	var longest := 0
	for spec: Dictionary in game.config.roster:
		longest = maxi(longest,int(spec.vision))
	game.terrain.prepare_vision(longest)

func base_vision() -> int:
	return int(game.config.roster[observer].vision) if observer >= 0 else -1

func _refresh_vision() -> void:
	vision = game.terrain.vision_from(sight_from,base_vision())
	sight = null
	update_sight()
	hud.queue_redraw()

## A local inspection can be opened by either seat, even between turns.
## Keep any unconfirmed route intact and never send inspection input.
func set_sight(enabled: bool) -> void:
	sight_mode = enabled
	sight_from = Rules.NONE
	sight_pin = Rules.NONE
	sight = null
	vision.clear()
	if enabled:
		dragging = false
		pending_repeat = false
		observer = 0
		if selected >= 0:
			observer = selected % game.config.roster.size()
			sight_from = game.units[selected].pos
			if not route.is_empty() and review.get("error","") == "":
				sight_from = route.back()
		_refresh_vision()
	hud.queue_redraw()

func update_sight() -> void:
	var target := sight_pin if sight_pin != Rules.NONE else hover
	if sight_from == Rules.NONE or target == Rules.NONE or target == sight_from:
		sight = null
	elif not sight or sight.start != sight_from or sight.finish != target:
		sight = game.terrain.sightline(sight_from,target,base_vision())

func _inspect(p: Vector2i, button: MouseButton) -> void:
	if p == Rules.NONE:
		return
	hover = p
	if button == MOUSE_BUTTON_LEFT:
		sight_from = p
		if sight_pin == p:
			sight_pin = Rules.NONE
		_refresh_vision()
		return
	elif button == MOUSE_BUTTON_RIGHT and sight_from != Rules.NONE:
		sight_pin = p if sight_pin == Rules.NONE else Rules.NONE
	update_sight()
	hud.queue_redraw()

func _process(dt: float) -> void:
	if session:
		session.poll()
		if session.online and not session.invitation.is_empty():
			var seconds := session.seconds_left()
			if invite_seconds != seconds:
				invite_seconds = seconds
				hud.queue_redraw()
	if not help:
		var move := Vector3(float(Input.is_key_pressed(KEY_D))-float(Input.is_key_pressed(KEY_A)),0,float(Input.is_key_pressed(KEY_S))-float(Input.is_key_pressed(KEY_W)))
		if move != Vector3.ZERO:
			center += move.normalized().rotated(Vector3.UP,yaw)*dt*zoom*0.7
			update_camera()
	if not sight_mode and not route.is_empty():
		hud.queue_redraw()

func refresh() -> void:
	for i in range(game.units.size()):
		var u := game.units[i]
		field.models[i].position = field.anchor(u.pos)
		field.models[i].rotation.y = -u.facing*PI/3
	reachable = game.search(selected,reverse) if game.can_act(selected) else {}
	review = game.preview(selected,route,reverse) if not route.is_empty() else {}
	if swapping >= 0:
		review = game.swap_preview(selected,swapping)
	hud.queue_redraw()

func cancel() -> void:
	route.clear()
	swapping = -1
	facing = -1
	rotate_mode = false
	dragging = false
	message = ""
	if held_reverse and not Input.is_key_pressed(KEY_V):
		held_reverse = false
		reverse = false
	refresh()

func choose(id: int) -> void:
	if id >= 0 and (not input_enabled() or not game.can_act(id)):
		message = "Finish this activation first" if game.active != -1 else "Select a friendly unit"
		hud.queue_redraw()
		return
	selected = id
	held_reverse = false
	reverse = false
	cancel()

func set_reverse(enabled: bool) -> void:
	if game.can_act(selected) and game.units[selected].vehicle:
		reverse = enabled
		cancel()

func preview_goal(p: Vector2i) -> void:
	if not game.can_act(selected) or p == Rules.NONE:
		return
	var u := game.units[selected]
	message = ""
	var other := int(game.occupied.get(p,-1))
	if other >= 0 and other != selected and game.units[other].team == game.team and Rules.distance(u.pos,p)==1:
		swapping = other
		route.clear()
	else:
		swapping = -1
		route = game.path(selected,p,reverse)
	refresh()

func append_hex(p: Vector2i) -> void:
	if p == Rules.NONE or not game.can_act(selected):
		return
	var origin: Vector2i = game.units[selected].pos
	var last: Vector2i = origin if route.is_empty() else route.back()
	if last == p:
		return
	# Interpolate skipped screen samples on fast drags, never route around obstacles.
	var steps := Rules.distance(last,p)
	for i in range(1,steps+1):
		var next := Field.nearest(Field.point(last).lerp(Field.point(p),float(i)/steps))
		var prev: Vector2i = route[-2] if route.size()>1 else origin
		if next == prev and not route.is_empty():
			route.pop_back()
		elif route.is_empty() or route.back()!=next:
			route.append(next)
	swapping = -1
	refresh()

func command(kind: String) -> void:
	if sight_mode or not input_enabled():
		return
	var cmd := {"kind":kind}
	if kind != "end":
		cmd.id = selected
	if kind == "move":
		cmd.merge({"path":route.duplicate(),"reverse":reverse})
	elif kind == "face":
		cmd.facing = facing
	elif kind == "swap":
		cmd.ally = swapping
	if session:
		session.submit(cmd)
		if session.pending != 0:
			cancel()
			message = "Waiting for host approval"
		return
	cmd.merge({"team":game.team,"revision":game.revision})
	var error := game.submit(cmd)
	if error != "":
		message = error
		hud.queue_redraw()
		return
	if kind == "end":
		choose(game.team*game.config.roster.size())
	else:
		cancel()
		message = "Order complete   /   Continue or end turn"

func confirm() -> void:
	if not review.is_empty() and not review.error.is_empty():
		return
	if swapping >= 0:
		command("swap")
	elif facing >= 0:
		command("face")
	elif not route.is_empty():
		command("move")

func action(key: String) -> void:
	if key == "Sight" and not help:
		set_sight(not sight_mode)
		return
	if sight_mode and key == "Observer":
		observer += 1
		if observer == game.config.roster.size():
			observer = -1 # Unlimited terrain-only trace.
		_refresh_vision()
		return
	if sight_mode and key not in ["Controls","Home","Leave"]:
		return
	if key == "Copy invite" and session and session.encrypted and not session.invitation.is_empty():
		DisplayServer.clipboard_set(session.invitation)
		copied_invite = true
		hud.queue_redraw()
		return
	if not input_enabled() and key not in ["Controls","Resume","Home","Leave"]:
		return
	match key:
		"Host Online","Join Online":
			if session:
				return
			_clear_online()
			online_seat = 0 if key == "Host Online" else 1
			if online_seat == 0 and not host_address.is_empty():
				preview_online(host_address)
			help = true
		"Paste address","Paste invitation":
			if online_seat >= 0:
				preview_online(DisplayServer.clipboard_get())
		"Start host","Join game":
			if online_seat >= 0 and not online_value.is_empty():
				if online_seat == 0:
					host_address = online_address
				start_session(online_seat,online_value,true,true)
		"Host DTLS":
			start_session(0,"",true)
		"Paste invite":
			if entering_code:
				start_session(1,DisplayServer.clipboard_get().strip_edges(),true)
		"Host":
			var number := Crypto.new().generate_random_bytes(4).decode_u32(0)
			start_session(0,"%06d" % (number%1000000))
		"Join":
			entering_code = true
			join_code = ""
			help = true
		"Connect":
			if join_code.length() == 6:
				start_session(1,join_code)
		"Back":
			_clear_online()
			entering_code = false
			join_code = ""
		"Leave":
			if session:
				leave_session()
		"End turn":
			if not route.is_empty() or swapping>=0 or facing>=0:
				message = "Confirm or cancel the preview first"
			else:
				command("end")
		"Confirm": confirm()
		"Cancel": cancel()
		"Reverse":
			held_reverse = false
			set_reverse(not reverse)
		"Facing":
			if not game.can_act(selected):
				return
			var enable := not rotate_mode
			cancel()
			rotate_mode = enable
		"Controls","Resume":
			set_sight(false)
			if session and not session.live:
				leave_session()
				return
			help = not help
			dragging = false
		"Home": reset_camera()
		"Restart":
			if session:
				return
			_replace_board(Rules.new())
			help = false
			choose(0)
			reset_camera()
	hud.queue_redraw()

func _input(e: InputEvent) -> void:
	if e is InputEventKey and not e.echo:
		if e.keycode == KEY_I:
			hud.queue_redraw()
			return
		if online_seat >= 0:
			if e.pressed and e.keycode in [KEY_ESCAPE,KEY_F1]:
				action("Back")
			return
		if entering_code and e.pressed:
			if e.keycode == KEY_ESCAPE:
				action("Back")
			elif e.keycode == KEY_BACKSPACE:
				join_code = join_code.left(-1)
			elif e.keycode in [KEY_ENTER,KEY_KP_ENTER]:
				action("Connect")
			elif e.unicode >= 48 and e.unicode <= 57 and join_code.length() < 6:
				join_code += String.chr(e.unicode)
			hud.queue_redraw()
			return
		if not help and e.pressed and (e.keycode == KEY_L or (sight_mode and e.keycode == KEY_ESCAPE)):
			action("Sight")
			return
		if e.pressed and e.keycode in [KEY_ESCAPE,KEY_F1]:
			if e.keycode == KEY_ESCAPE and not help and (dragging or rotate_mode or swapping >= 0 or not route.is_empty()):
				cancel()
			else:
				action("Controls")
			return
		if help:
			return
		if sight_mode and e.pressed and e.keycode not in [KEY_HOME,KEY_Q,KEY_E]:
			if e.keycode == KEY_TAB:
				action("Observer")
			return
		if not input_enabled() and e.keycode in [KEY_V,KEY_F,KEY_SPACE,KEY_ENTER,KEY_KP_ENTER,KEY_BACKSPACE]:
			return
		if e.keycode == KEY_V:
			if e.pressed:
				if not reverse:
					set_reverse(true)
					held_reverse = reverse
			elif held_reverse and route.is_empty():
				held_reverse = false
				set_reverse(false)
			return
		if not e.pressed:
			return
		match e.keycode:
			KEY_F:
				if game.can_act(selected):
					action("Facing")
			KEY_SPACE: action("End turn")
			KEY_ENTER,KEY_KP_ENTER: confirm()
			KEY_BACKSPACE: cancel()
			KEY_HOME: reset_camera()
			KEY_F3: diagnostics = not diagnostics
			KEY_Q: yaw += PI/3
			KEY_E: yaw -= PI/3
		update_camera()
	if e is InputEventMouseButton:
		if not e.pressed:
			if e.button_index == MOUSE_BUTTON_RIGHT and dragging:
				dragging = false
				if not help and not hud.blocked(e.position) and pending_repeat and e.position.distance_to(start_pixel)<5 and pick(e.position)==previous_hex:
					confirm()
			return
		var button: String = hud.hit(e.position)
		if button != "" and e.button_index == MOUSE_BUTTON_LEFT:
			action(button)
			return
		if help or hud.blocked(e.position):
			return
		if e.button_index in [MOUSE_BUTTON_WHEEL_UP,MOUSE_BUTTON_WHEEL_DOWN]:
			var anchor := ground(e.position)
			zoom = clampf(zoom*(0.89 if e.button_index==MOUSE_BUTTON_WHEEL_UP else 1.0/0.89),7,86)
			update_camera()
			center += anchor-ground(e.position)
			update_camera()
			return
		if sight_mode:
			_inspect(pick(e.position),e.button_index)
			return
		if not input_enabled():
			return
		var p := pick(e.position)
		if rotate_mode:
			if e.button_index == MOUSE_BUTTON_LEFT:
				var side := hud.facing_hit(e.position)
				if side < 0:
					return
				if side == game.units[selected].facing:
					cancel()
				elif side == facing:
					confirm()
				else:
					facing = side
					field.models[selected].rotation.y = -side*PI/3
					hud.queue_redraw()
			return
		if e.button_index == MOUSE_BUTTON_LEFT:
			choose(hud.unit_hit(e.position, int(game.occupied.get(p,-1))))
		if e.button_index == MOUSE_BUTTON_RIGHT and game.can_act(selected) and p!=Rules.NONE:
			start_pixel = e.position
			previous_hex = p
			dragging = true
			pending_repeat = (not route.is_empty() and p==route.back()) or (swapping>=0 and game.units[swapping].pos==p)
			if not pending_repeat:
				facing = -1
				preview_goal(p)
	if e is InputEventMouseMotion and not help:
		if e.button_mask & MOUSE_BUTTON_MASK_MIDDLE:
			if e.alt_pressed:
				yaw -= e.relative.x*0.008
				tilt = clampf(tilt+e.relative.y*0.2,32,90)
			else:
				center += ground(e.position-e.relative)-ground(e.position)
			update_camera()
		hover = pick(e.position) if not hud.blocked(e.position) else Rules.NONE
		if sight_mode:
			update_sight()
		elif dragging and e.button_mask & MOUSE_BUTTON_MASK_RIGHT and hover!=previous_hex:
			pending_repeat = false
			previous_hex = hover
			append_hex(hover)
		hud.queue_redraw()
