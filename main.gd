extends Node3D

const Rules := preload("res://simulation/match.gd")
const Battle := preload("res://simulation/tank_battle.gd")
const Gun := preload("res://simulation/tank_aim.gd")
const Volley := Gun.Volley
const WEAPON_KEYS := {"Auto":Volley.Weapon.AUTO,"Autocannon":Volley.Weapon.AC,"AP":Volley.Weapon.AP,"HE":Volley.Weapon.HE,
	"MG":Volley.Weapon.MG,"Rifles":Volley.Weapon.RIFLES,"Light AT":Volley.Weapon.LIGHT_AT,
	"Missile":Volley.Weapon.MISSILE,"AT gun":Volley.Weapon.LIGHT_AT}
const WEAPON_SHORTCUTS := {
	"IFV":["Auto","Autocannon","MG"], "MBT":["Auto","AP","HE","MG"], "INF":["Auto","Rifles","MG","Light AT"], "REC":["Auto","MG"],
	"ATGM":["Auto","Missile","Rifles"], "SCT":["Auto","Rifles"], "HAT":["Auto","Rifles","MG","AT gun"]
}
const FogDrill := preload("res://simulation/fog_drill.gd")
const Session := preload("res://network/drill_session.gd")
const Route := Session.Link.Route
const MatchClock := Session.MatchClock
const Vote := MatchClock.Vote
const DRAW_ACTIONS := {"Offer draw":Vote.OFFER,"Accept draw":Vote.ACCEPT,"Decline":Vote.DECLINE,"Withdraw":Vote.WITHDRAW}
var _local_timer: MatchClock
var _clock_second := -1
const Field := preload("res://view/field.gd")
const Overlay := preload("res://view/hud.gd")
const DeckPanel := preload("res://view/deck_panel.gd")
const MatchRecord := preload("res://reports/match_record.gd")
const ReportPanel := preload("res://view/report_panel.gd")
var record: MatchRecord
var report_panel: ReportPanel
var _local_record: MatchRecord
# Final, filtered records only. Never retain a previous board or authority.
var _previous_reports: Array[MatchRecord] = []
var deck_panel: DeckPanel
var _blue_cards: Array = []
const Plan := Session.Plan
const Edit := Plan.Edit
var _local_picks: Array = []
var _blue_army: Dictionary = {}
var deploy_fog := false
var deploy_card := -1
var deploy_unit := -1
var _deploy_focus := Rules.NONE
var _local_decks := false
var crossings := "--ridge-pass" not in OS.get_cmdline_user_args()
var game: Rules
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
var transfer := ""
var transfer_dest := Rules.NONE
var hover := Rules.NONE
var sight_mode := false
var sight_from := Rules.NONE
var sight_pin := Rules.NONE
var sight: Rules.Terrain.Trace
var aim: Gun
var aim_check: Gun.Check
var fire_order: Dictionary = {}
var recovery_review := false
var recruiting := false
var recruit_index := -1
var recruit_cargo := -1
var recruit_spawn := 0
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
var network_fog := false
var fog: FogDrill
var passing := false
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
var balance_page := 0
const BALANCE_ROWS := 10
var _preset: Dictionary

func _ready() -> void:
	var preset := Session.Link.Balance.new(Rules.fixture(crossings))
	if preset.error!="":
		# Bad edits must not enter the movement or combat rules.
		var notice := Label.new()
		notice.text = "Check data/drill.json and restart.  "+preset.error
		add_child(notice)
		set_process(false)
		set_process_input(false)
		return
	_preset = preset.fixture
	if crossings:
		var settings := _preset.duplicate(true)
		var starter := Rules.Deck.starter(settings.roster)
		_local_picks = [starter,starter.duplicate()]
		game = Plan.new(settings,0,starter)
		selected = -1
		deploy_card = (game as Plan).command
	else:
		game = Battle.new(_preset.duplicate(true))
		record = MatchRecord.new(game)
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
	network_fog = "--fog" in args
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

func _park_record() -> void:
	if _local_timer:
		_local_timer.hold(Time.get_ticks_msec())
	_local_record = record
	if record:
		record.pause()
	record = null
	report_panel = null

func _restore_record() -> void:
	if _local_timer:
		_local_timer.resume(Time.get_ticks_msec())
	_previous_reports.clear()
	report_panel = null
	record = _local_record
	_local_record = null
	if record:
		record.resume()

func start_session(seat: int, code: String, secure: bool = false, online: bool = false) -> void:
	if session or fog:
		return
	copied_invite = false
	_park_record()
	_clear_online()
	local_game = game
	local_selection = selected
	entering_code = false
	join_code = ""
	help = true
	choose(-1)
	session = Session.new(seat,network_fog,crossings,Session.Host.settings(network_fog,crossings,_preset))
	balance_page = 0
	session.balance_changed.connect(hud.queue_redraw)
	session.draw_changed.connect(hud.queue_redraw)
	session.rematch_changed.connect(hud.queue_redraw)
	session.rematch_started.connect(_on_rematch)
	session.lobby_changed.connect(_on_lobby)
	session.deployment_changed.connect(_on_deployment)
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
	field.hide()
	field.queue_free()
	field = Field.new()
	add_child(field)
	field.build(game)
	field.set_tilt(tilt)
	_prepare_vision()
	hud.markers.clear()
	hover = Rules.NONE

func _show_deck(settings: Dictionary,seat: int,with_fog: bool) -> void:
	deck_panel = DeckPanel.new(settings,seat,session!=null,with_fog)
	add_child(deck_panel)
	help = false
	dragging = false
	hud.buttons.clear()
	hud.queue_redraw()

func _close_deck() -> void:
	if deck_panel:
		deck_panel.queue_free()
		deck_panel = null
		hud.buttons.clear()
		hud.queue_redraw()

func _on_lobby() -> void:
	if not deck_panel:
		_show_deck(session.view.config,session.seat,session.fog)
	deck_panel.locked = session.locked
	deck_panel.other_ready = session.other_ready
	hud.queue_redraw()

func _deck_action(key: String) -> void:
	if key=="Leave" and session:
		leave_session()
		return
	if key=="Cancel" and not session:
		_blue_cards = []
		_close_deck()
		return
	if deck_panel.handoff:
		if key=="Ready":
			deck_panel.handoff = false
			hud.buttons.clear()
			hud.queue_redraw()
		return
	if key!="Lock deck":
		deck_panel.edit(key)
		hud.queue_redraw()
		return
	if not Rules.Deck.error(deck_panel.roster,deck_panel.cards).is_empty():
		return
	if session:
		session.lock_deck(deck_panel.cards)
		return
	var cards := deck_panel.cards.duplicate()
	var with_fog := deck_panel.fog
	_close_deck()
	if _blue_cards.is_empty():
		_blue_cards = cards
		_show_deck(game.config,1,with_fog)
		deck_panel.handoff = true
		return
	var picks := [_blue_cards,cards]
	_blue_cards = []
	_local_setup(picks,with_fog)
	_pass_screen()

func _local_setup(picks: Array = [],with_fog: bool = false) -> void:
	_local_timer = null
	record = null
	report_panel = null
	var settings := _preset.duplicate(true)
	var starter := Rules.Deck.starter(settings.roster)
	_local_picks = [starter,starter.duplicate()] if picks.is_empty() else picks
	_blue_army = {}
	fog = null
	_local_decks = false
	deploy_fog = with_fog
	_show_plan(Plan.new(settings,0,_local_picks[0]))

func _show_plan(plan: Plan) -> void:
	_close_deck()
	help = false
	diagnostics = false
	deploy_card = plan.command
	deploy_unit = -1
	_deploy_focus = Rules.NONE
	hud.buttons.clear()
	_replace_board(plan)
	choose(-1)
	reset_camera()

func _on_deployment() -> void:
	if game!=session.plan:
		_show_plan(session.plan)
		return
	if not session.editing:
		_update_deployment()

func _update_deployment() -> void:
	if _deploy_focus!=Rules.NONE:
		deploy_unit = game.occupied.get(_deploy_focus,-1)
		_deploy_focus = Rules.NONE
		if deploy_unit>=0:
			deploy_card = -1
	if deploy_unit>=0 and not game.units[deploy_unit].has("hp"):
		deploy_unit = -1
	refresh()

func _finish_local_plan(plan: Plan) -> void:
	if plan.team==0:
		_blue_army = plan.formation
		_show_plan(Plan.new(_preset.duplicate(true),1,_local_picks[1]))
		_pass_screen()
		return
	var armies := [_blue_army,plan.formation]
	_blue_army = {}
	var first := randi_range(0,1)
	var settings := _preset.duplicate(true)
	_local_decks = true
	if deploy_fog:
		fog = FogDrill.new(settings,true,_local_picks,armies,first)
		_replace_board(fog.view())
	else:
		_replace_board(Battle.new(settings,true,_local_picks,armies,first))
	_local_timer = MatchClock.new(game.terrain.preset.clock,first,deploy_fog)
	record = MatchRecord.new(game)
	_local_picks = []
	if _check_damage():
		return
	if finished():
		choose(-1)
		field.hide()
	else:
		_pass_screen()

func _deploy_edit(kind: int,id: int = -1,p: Vector2i = Rules.NONE) -> void:
	var plan := game as Plan
	message = ""
	_deploy_focus = p
	var error := session.deploy(kind,id,p) if session else plan.edit(kind,id,p)
	if game!=plan:
		return # Last ready or expiry already started play.
	if error!="":
		_deploy_focus = Rules.NONE
		message = error
	elif not session:
		if plan.ready:
			_finish_local_plan(plan)
			return
		_update_deployment()
	hud.queue_redraw()

func _deployment_action(key: String) -> void:
	var plan := game as Plan
	if key=="Leave" and session:
		leave_session()
		return
	if session and session.editing:
		return
	if key=="Ready" or key=="Unready":
		_deploy_edit(Edit.UNREADY if plan.ready else Edit.READY)
		return
	if plan.ready:
		return
	message = ""
	match key:
		"Undo": _deploy_edit(Edit.UNDO)
		"Passenger":
			var rider := plan.passenger(deploy_unit)
			if rider>=0:
				deploy_unit = rider
		"Rotate": _deploy_edit(Edit.TURN,deploy_unit)
		"Refund": _deploy_edit(Edit.REFUND,deploy_unit)
		"Restart":
			if not session:
				_local_setup()
		"Controls":
			if not session and plan.team==0:
				help = true
		"Fog drill":
			if not session and plan.team==0 and plan.occupied.is_empty():
				deploy_fog = not deploy_fog
				help = false
		"Decks":
			if not session and plan.team==0 and plan.occupied.is_empty():
				_show_deck(plan.config,0,deploy_fog)
		"Cancel":
			deploy_unit = -1
			deploy_card = -1
		_:
			if key in plan.reserves.decks[plan.team]:
				deploy_card = Rules.Deck.catalogue(plan.config.roster).find(key)
				deploy_unit = -1
	hud.queue_redraw()

func _deployment_input(e: InputEvent) -> void:
	var plan := game as Plan
	if e is InputEventKey and e.pressed and not e.echo:
		match e.keycode:
			KEY_ENTER,KEY_KP_ENTER: action("Ready")
			KEY_F1: action("Controls")
			KEY_ESCAPE: action("Cancel")
			KEY_Z: action("Undo")
			KEY_F: action("Rotate")
			KEY_P: action("Passenger")
			KEY_DELETE,KEY_BACKSPACE: action("Refund")
			KEY_1,KEY_2,KEY_3,KEY_4,KEY_5,KEY_6,KEY_7,KEY_8,KEY_9:
				var index: int = e.keycode-KEY_1
				if index<plan.config.roster.size():
					action(plan.config.roster[index].code)
	elif e is InputEventMouseMotion:
		hover = pick(e.position)
		hud.queue_redraw()
	elif e is InputEventMouseButton and e.pressed:
		if e.button_index==MOUSE_BUTTON_RIGHT:
			action("Cancel")
			return
		if e.button_index!=MOUSE_BUTTON_LEFT:
			return
		var button := hud.hit(e.position)
		if button!="":
			action(button)
			return
		if plan.ready or (session and session.editing):
			return
		var p := pick(e.position)
		var id := hud.unit_hit(e.position,plan.occupied.get(p,-1))
		if id>=0 and plan.units[id].code=="IFV" and plan.passenger(id)<0:
			if deploy_card>=0 and not plan.config.roster[deploy_card].vehicle:
				_deploy_edit(Edit.BUY,deploy_card,plan.units[id].pos)
				return
			if deploy_unit>=0 and not plan.units[deploy_unit].vehicle:
				_deploy_edit(Edit.MOVE,deploy_unit,plan.units[id].pos)
				return
		if id>=0:
			deploy_card = -1
			deploy_unit = id
			message = ""
			hud.queue_redraw()
		elif deploy_card>=0:
			_deploy_edit(Edit.BUY,deploy_card,p)
		elif deploy_unit>=0:
			_deploy_edit(Edit.MOVE,deploy_unit,p)

func _start_fog() -> void:
	if crossings:
		_local_setup([],true)
		return
	if not fog:
		local_game = game
		local_selection = selected
		_park_record()
	fog = FogDrill.new(_preset.duplicate(true),true)
	diagnostics = false
	help = false
	hud.buttons.clear()
	_replace_board(fog.view())
	record = MatchRecord.new(game)
	reset_camera()
	choose(game.first_available())
	message = "Try a road move to T16 to test first contact"

func _refresh_fog() -> void:
	game = fog.view()
	game.terrain = field.map # Preserve the public sightline cache.
	hud.markers.clear()

func _pass_screen() -> void:
	passing = true
	field.hide()
	set_sight(false)
	observer = 0
	hover = Rules.NONE
	previous_hex = Rules.NONE
	start_pixel = Vector2.ZERO
	pending_repeat = false
	hud.buttons.clear()
	choose(-1)
	reset_camera()

func _take_seat() -> void:
	passing = false
	if _local_timer and not game is Plan:
		_local_timer.resume(Time.get_ticks_msec())
	hud.buttons.clear()
	choose(-1 if game is Plan else game.first_available())
	field.show()

func _on_rematch() -> void:
	if record and record.stopped:
		_previous_reports.append(record)
	record = null
	report_panel = null
	help = true
	recruiting = false
	dragging = false
	held_reverse = false
	pending_repeat = false
	hover = Rules.NONE
	hud.buttons.clear()
	hud.markers.clear()
	field.hide()
	choose(-1)
	hud.queue_redraw()

func _on_snapshot() -> void:
	_close_deck()
	if aim:
		set_sight(false)
	hud.markers.clear()
	if session.view.revision == 0:
		_replace_board(session.view)
		report_panel = null
		record = MatchRecord.new(session.view,Time.get_ticks_msec(),session.match_number)
		reset_camera()
		help = false
		DisplayServer.window_set_title("Hex Tactics  /  " + ("Blue host" if session.seat == 0 else "Red guest"))
	elif record:
		record.accepted(session.view)
	if finished():
		_show_result()
	elif game.team != session.seat:
		choose(-1)
	elif game.active >= 0:
		choose(game.active)
		message = _contact_stop() if session.view.paused else "Order complete   /   Continue or end turn"
	else:
		choose(game.first_available())
	if session.view.revision==0 and not finished() and (crossings or session.match_number>1):
		var prefix := "Coin toss" if session.match_number==1 else "Match %d" % session.match_number
		message = prefix+"   /   "+("Blue" if game.team==0 else "Red")+" moves first"

func _on_rejected(reason: String) -> void:
	if record:
		record.rejected()
	_deploy_focus = Rules.NONE
	cancel()
	message = reason

func _on_stopped(reason: String) -> void:
	if record:
		record.stop()
	_close_deck()
	recruiting = false
	if finished():
		# The other player can leave after receiving the result.
		hud.queue_redraw()
		return
	set_sight(false)
	choose(-1)
	message = reason
	help = true

func leave_session() -> void:
	_close_deck()
	var remind := session.online and session.seat == 0
	session.close()
	session = null
	_restore_record()
	if game != local_game:
		_replace_board(local_game)
	local_game = null
	help = false
	choose(local_selection)
	if game is Plan:
		deploy_card = (game as Plan).command
		deploy_unit = -1
		reset_camera()
	if remind:
		message = "Host closed. Disable the playit tunnel."
	DisplayServer.window_set_title("Hex Tactics")

func input_enabled() -> bool:
	return not game is Plan and not deck_panel and not passing and not finished() and (not session or (session.live and session.pending == 0 and session.seat == game.team))

func battle() -> Battle:
	return game as Battle if not session and not fog else null

func combat_enabled() -> bool:
	if session:
		return session.live and game==session.view
	return fog!=null or game is Battle

func finished() -> bool:
	if session:
		return game==session.view and session.view.winner>=0
	if fog:
		return (game as FogDrill.View).winner>=0
	var local := battle()
	return local!=null and local.winner>=0

func showing_fog() -> bool:
	return fog!=null or (session!=null and session.fog and game==session.view)

func _contact_stop() -> String:
	var options := "Reroute, aim (G) or end turn" if can_aim() else "Reroute or end turn"
	return "Enemy on route   /   Stopped at %s   /   %s" % [game.label(game.units[selected].pos),options]

func reset_camera() -> void:
	center = Vector3.ZERO
	yaw = 0.0
	tilt = 58.0
	zoom = 37.0 if crossings else 16.0
	if game is Plan:
		center = Field.point(Vector2i(-12,0)*(1-2*game.team))
		zoom = 17.0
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

func foot_observer() -> bool:
	return observer>=0 and not game.config.roster[observer].vehicle

func base_vision() -> int:
	return int(game.config.roster[observer].vision) if observer >= 0 else -1

func can_aim() -> bool:
	return input_enabled() and Gun.available(game,selected)

func _refresh_vision() -> void:
	vision = game.terrain.vision_from(sight_from,base_vision(),foot_observer())
	# Only visible occupants can replace the default street endpoint.
	if sight_from!=Rules.NONE and base_vision()>=0:
		for p: Vector2i in game.occupied:
			if p!=sight_from and _roof_target(p):
				if game.terrain.sightline(sight_from,p,base_vision(),foot_observer(),true).visible():
					vision[p] = true
				else:
					vision.erase(p)
	sight = null
	update_sight()
	hud.queue_redraw()

## Terrain inspection works between turns. Direct fire needs an acting
## unit. Both previews preserve unconfirmed orders and stay local.
func set_sight(enabled: bool,aiming: bool = false) -> void:
	if enabled and aiming and not can_aim():
		return
	sight_mode = enabled
	fire_order = {}
	aim = null
	aim_check = null
	sight_from = Rules.NONE
	sight_pin = Rules.NONE
	sight = null
	vision.clear()
	if enabled:
		dragging = false
		pending_repeat = false
		if aiming:
			aim = Gun.new(game,selected,route,reverse,swapping,facing)
			sight_from = aim.origin
			update_sight()
			hud.queue_redraw()
			return
		observer = 0
		if selected >= 0:
			observer = game.reserves.types[selected]
			sight_from = game.units[selected].pos
			if not route.is_empty() and review.get("error","") == "":
				sight_from = route.back()
		_refresh_vision()
	hud.queue_redraw()

func _roof_target(p: Vector2i) -> bool:
	return game.occupied.has(p) and game.cells[p].tower and not game.units[game.occupied[p]].vehicle

func update_sight() -> void:
	var target := sight_pin if sight_pin != Rules.NONE else hover
	if sight_from == Rules.NONE or target == Rules.NONE or target == sight_from:
		sight = null
		aim_check = null
	elif not sight or sight.start != sight_from or sight.finish != target:
		if aim:
			aim_check = aim.inspect(target)
			sight = aim_check.trace if aim_check else null
		else:
			sight = game.terrain.sightline(sight_from,target,base_vision(),foot_observer(),_roof_target(target))

func _inspect(p: Vector2i, button: MouseButton) -> void:
	if p == Rules.NONE:
		return
	hover = p
	if aim:
		if button not in [MOUSE_BUTTON_LEFT,MOUSE_BUTTON_RIGHT]:
			return
		sight_pin = p if p!=sight_pin and p!=sight_from else Rules.NONE
		if sight_pin==Rules.NONE and aim_check and aim_check.volley:
			aim_check.volley.choose(Volley.Weapon.AUTO)
	elif button == MOUSE_BUTTON_LEFT:
		sight_from = p
		if sight_pin == p:
			sight_pin = Rules.NONE
		_refresh_vision()
		return
	elif button == MOUSE_BUTTON_RIGHT and sight_from != Rules.NONE:
		sight_pin = p if sight_pin == Rules.NONE else Rules.NONE
	update_sight()
	hud.queue_redraw()

func match_timer() -> MatchClock:
	if session:
		return session.timer if session.live and game==session.view else null
	return _local_timer

func _show_result() -> void:
	_close_deck()
	report_panel = null
	recruiting = false
	help = false
	_clear_online()
	entering_code = false
	set_sight(false)
	hud.buttons.clear()
	if showing_fog():
		field.hide()
	choose(-1)

func _local_finish(reason: Rules.End) -> void:
	_local_timer.hold(Time.get_ticks_msec())
	if fog:
		fog.conclude(reason)
		_refresh_fog()
	else:
		battle().conclude(reason)
	if record:
		record.accepted(game)
	_show_result()

func _check_damage() -> bool:
	if not _local_timer or finished():
		return false
	var possible := fog.damage_possible() if fog else battle().damage_possible()
	if possible:
		return false
	_local_finish(Rules.End.EXHAUSTED)
	return true

func _local_expiry(now: int) -> bool:
	if not session and _local_timer and not finished() and _local_timer.expired(now):
		_local_finish(Rules.End.TIME)
		return true
	return false

func _vote(action_id: int) -> void:
	var timer := match_timer()
	if not timer or passing or finished() or help or _local_expiry(Time.get_ticks_msec()):
		return
	if session:
		session.vote(action_id)
	elif timer.allowed(game.team,action_id):
		if action_id==Vote.ACCEPT:
			_local_finish(Rules.End.AGREEMENT)
		else:
			timer.change_offer(game.team if action_id==Vote.OFFER else -1)
			hud.buttons.clear()
			hud.queue_redraw()

func _process(dt: float) -> void:
	if record and record.metrics.sampling:
		if report_panel or passing or deck_panel or help:
			record.metrics.skip_frame()
		elif record.metrics.frame() and session:
			var estimates := session.estimates()
			if not estimates.is_empty():
				record.metrics.network(estimates.rtt_ms,estimates.loss)
	if passing:
		return
	if session:
		session.poll()
		if session.online and not session.invitation.is_empty():
			var seconds := session.seconds_left()
			if invite_seconds != seconds:
				invite_seconds = seconds
				hud.queue_redraw()
	var timer := match_timer()
	if timer and not finished():
		var now := Time.get_ticks_msec()
		if _local_expiry(now):
			return
		var second := ceili(timer.remaining(timer.side,now)/1000.0)
		if _clock_second!=second:
			_clock_second = second
			hud.queue_redraw()
	if deck_panel or game is Plan or report_panel:
		return
	if not help and not recruiting and not recovery_review and fire_order.is_empty() and not finished():
		var move := Vector3(float(Input.is_key_pressed(KEY_D))-float(Input.is_key_pressed(KEY_A)),0,float(Input.is_key_pressed(KEY_S))-float(Input.is_key_pressed(KEY_W)))
		if move != Vector3.ZERO:
			center += move.normalized().rotated(Vector3.UP,yaw)*dt*zoom*0.7
			update_camera()
	if not sight_mode and not route.is_empty():
		hud.queue_redraw()

func refresh() -> void:
	for i in range(game.units.size()):
		var u := game.units[i]
		field.models[i].visible = u.has("pos")
		if not u.has("pos"):
			field.models[i].transform = Transform3D.IDENTITY
			continue
		if field.models[i].get_child_count()==0:
			field.make_model(field.models[i],u.code,Field.TEAMS[u.team])
		field.models[i].position = field.anchor(u.pos)
		field.models[i].rotation.y = -u.facing*PI/3
	reachable = game.search(selected,reverse) if game.can_act(selected) else {}
	review = game.preview(selected,route,reverse) if not route.is_empty() else {}
	if transfer!="":
		review = game.transport_preview(transfer,selected,transfer_dest)
	elif swapping >= 0:
		review = game.swap_preview(selected,swapping)
	hud.queue_redraw()

func cancel() -> void:
	recovery_review = false
	transfer = ""
	transfer_dest = Rules.NONE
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

func _empty_transport(ally: int) -> bool:
	return ally>=0 and game.can_act(selected) and not game.units[selected].vehicle \
		and game.units[ally].team==game.team and game.units[ally].code=="IFV" and game.passenger(ally)<0

func can_board() -> bool:
	return _empty_transport(swapping)

func _select_transfer(key: String) -> void:
	if not game.can_act(selected) or not input_enabled() or sight_mode or help:
		return
	if key in ["Unload","Exit squad"] and game.passenger(selected)>=0:
		if key=="Exit squad" and game.active!=-1:
			message = "The IFV has acted. Use Unload to end the turn."
			hud.queue_redraw()
			return
		cancel()
		transfer = "exit" if key=="Exit squad" else "unload"
	elif key=="Board" and can_board():
		transfer = "board"
		transfer_dest = game.units[swapping].pos
	elif key=="Swap" and transfer=="board":
		transfer = ""
		transfer_dest = Rules.NONE
	else:
		return
	dragging = false
	pending_repeat = false
	refresh()

func preview_goal(p: Vector2i) -> void:
	if not game.can_act(selected) or p == Rules.NONE:
		return
	if transfer in ["unload","exit"]:
		transfer_dest = p
		refresh()
		return
	transfer = ""
	transfer_dest = Rules.NONE
	var u := game.units[selected]
	message = ""
	var other := int(game.occupied.get(p,-1))
	if other >= 0 and other != selected and game.units[other].team == game.team and Rules.distance(u.pos,p)==1:
		swapping = other
		route.clear()
		if can_board():
			transfer = "board"
			transfer_dest = p
	else:
		swapping = -1
		route = game.path(selected,p,reverse)
	refresh()

func append_hex(p: Vector2i) -> void:
	transfer = ""
	transfer_dest = Rules.NONE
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
	var received := Time.get_ticks_msec()
	if _local_expiry(received):
		return
	var cmd := {"kind":kind}
	if kind=="purchase":
		cmd.merge({"index":recruit_index,"spawn":recruit_spawn})
		if recruit_cargo>=0:
			cmd.cargo = recruit_cargo
	elif kind!="end":
		cmd.id = selected
	if kind in Rules.TRANSPORT:
		cmd.dest = transfer_dest
	elif kind == "move":
		cmd.merge({"path":route.duplicate(),"reverse":reverse})
	elif kind == "face":
		cmd.facing = facing
	elif kind == "swap":
		cmd.ally = swapping
	if record:
		record.submitted(game,cmd)
	if session:
		session.submit(cmd)
		if session.pending != 0:
			cancel()
			message = "Waiting for host approval"
		return
	cmd.merge({"team":game.team,"revision":game.revision})
	var error := fog.submit(cmd) if fog else game.submit(cmd)
	if error != "":
		if record:
			record.rejected()
		message = error
		hud.queue_redraw()
		return
	if fog:
		_refresh_fog()
	if record:
		record.accepted(game)
	if _local_timer:
		_local_timer.accepted(received,kind,game.team,fog!=null and fog.quiet_for(game.team))
		if game.team==cmd.team:
			_local_timer.resume(Time.get_ticks_msec())
	if game.team!=cmd.team:
		if fog or _local_decks:
			_pass_screen()
		else:
			choose(game.first_available())
		return
	if fog and (game as FogDrill.View).paused:
		cancel()
		message = _contact_stop()
		return
	if kind=="exit":
		choose(game.active)
		message = "Squad active   /   Move, aim or end turn"
	elif kind=="purchase":
		choose(game.active)
		message = "Reinforcement ready   /   Move or end turn" if not can_aim() else "Ready   /   Move, aim or end turn"
	else:
		cancel()
		if not combat_enabled() or not can_aim():
			message = "Order complete   /   Continue or end turn"

func confirm() -> void:
	if not review.is_empty() and not review.error.is_empty():
		return
	if transfer!="":
		command(transfer)
	elif swapping >= 0:
		command("swap")
	elif facing >= 0:
		command("face")
	elif not route.is_empty():
		command("move")

func pinned_volley() -> Volley:
	return aim_check.volley if aim_check and sight_pin!=Rules.NONE else null

func fire_available() -> bool:
	if aim and aim.shooter=="SPG":
		return combat_enabled() and input_enabled() and sight_pin!=Rules.NONE and aim_check!=null \
			and aim_check.status==Gun.Status.CLEAR and not has_pending_move() and not aim.planned
	var hit := pinned_volley()
	return combat_enabled() and input_enabled() and hit!=null and hit.damage>0 \
		and not has_pending_move() and not aim.planned

func has_pending_move() -> bool:
	return not route.is_empty() or swapping>=0 or facing>=0 or transfer!=""

func _prepare_fire() -> void:
	if not fire_available():
		return
	fire_order = {"team":game.team,"revision":game.revision,"id":selected}
	if aim.shooter=="SPG":
		fire_order.merge({"kind":"shell","dest":sight_pin})
	else:
		fire_order.merge({"kind":"attack","target":game.occupied[sight_pin]})
		fire_order.merge(pinned_volley().selection())
	hud.buttons.clear()
	hud.queue_redraw()

func _confirm_fire() -> void:
	if not combat_enabled() or not input_enabled() or fire_order.is_empty():
		return
	if session:
		var order := fire_order
		set_sight(false)
		hud.buttons.clear()
		hover = Rules.NONE
		if order.revision!=game.revision or order.team!=game.team:
			_on_rejected("Stale order")
			return
		# The session supplies the seat, request ID and current revision.
		order.erase("team")
		order.erase("revision")
		if record:
			record.submitted(game,order)
		session.submit(order)
		if session.pending!=0:
			message = "Waiting for host approval"
		return
	var received := Time.get_ticks_msec()
	if _local_expiry(received):
		return
	if record:
		record.submitted(game,fire_order)
	var error := fog.submit(fire_order) if fog else game.submit(fire_order)
	set_sight(false)
	hud.buttons.clear()
	hud.markers.clear()
	hover = Rules.NONE
	if fog:
		_refresh_fog()
	if record:
		if error.is_empty():
			record.accepted(game)
		else:
			record.rejected()
	if error.is_empty() and _local_timer:
		_local_timer.accepted(received,"attack",game.team,fog!=null and fog.quiet_for(game.team))
		if _check_damage():
			return
	if fog:
		if error.is_empty():
			if not finished():
				_pass_screen()
				return
			field.hide() # Both players can read the result without seeing a private board.
	if not fog and _local_decks and error.is_empty() and not finished():
		_pass_screen()
		return
	choose(game.first_available())
	if not error.is_empty():
		message = error

func _open_recruitment() -> void:
	if game.economy.is_empty() or not input_enabled() or help or sight_mode:
		return
	if has_pending_move() or dragging or rotate_mode:
		message = "Confirm or cancel the preview first"
		hud.queue_redraw()
		return
	recruiting = true
	recruit_index = -1
	recruit_cargo = -1
	recruit_spawn = game.team
	for side: int in [game.team,1-game.team]:
		var zone := game.terrain.income.keys().find(game.terrain.homes[side])
		if game.economy.control[zone]==game.team and not game.occupied.has(game.terrain.spawns[side]):
			recruit_spawn = side
			break
	hud.buttons.clear()
	hud.queue_redraw()

func _recruit_action(key: String) -> void:
	if key=="Cancel":
		recruiting = false
	elif key=="Recruit":
		if not input_enabled() or game.purchase_error(recruit_index,recruit_spawn,recruit_cargo)!="":
			return
		recruiting = false
		command("purchase")
	elif key=="Passenger" and recruit_index>=0 and game.config.roster[recruit_index].code=="IFV":
		var options := [-1]
		for i in game.config.roster.size():
			var spec: Dictionary = game.config.roster[i]
			if not spec.vehicle and spec.code in game.reserves.decks[game.team]:
				options.append(i)
		recruit_cargo = options[(options.find(recruit_cargo)+1)%options.size()]
	elif key in game.terrain.homes:
		recruit_spawn = game.terrain.homes.find(key)
	else:
		for i in game.config.roster.size():
			if game.config.roster[i].code==key and key in game.reserves.decks[game.team]:
				recruit_index = i
				recruit_cargo = -1
	hud.buttons.clear()
	hud.queue_redraw()

func report_count() -> int:
	return _previous_reports.size()+int(record!=null)

func displayed_report() -> MatchRecord:
	var index := report_panel.match_index
	return _previous_reports[index] if index<_previous_reports.size() else record

func _open_report(index: int) -> void:
	if index<0 or index>=report_count():
		return
	var source := _previous_reports[index] if index<_previous_reports.size() else record
	report_panel = ReportPanel.new(source,index,report_count())

func action(key: String) -> void:
	if report_panel:
		if key=="Close":
			report_panel = null
		elif key in ["Previous match","Next match"]:
			_open_report(report_panel.match_index+(-1 if key=="Previous match" else 1))
		else:
			report_panel.action(key,displayed_report())
		hud.buttons.clear()
		hud.queue_redraw()
		return
	if recovery_review:
		if key in ["Start recovery","Cancel"]:
			recovery_review = false
			hud.buttons.clear()
			hud.queue_redraw()
			if key=="Start recovery" and input_enabled() and game.recovery_error(selected)=="":
				command("recover")
		return
	if key=="Report":
		var browsing := session and not session.live and (session.failure!="" or (session.selecting and not session.locked))
		if ((record and not deck_panel) or browsing) and report_count()>0 and not passing and not recruiting and fire_order.is_empty() \
				and not entering_code and online_seat<0 and not dragging:
			_open_report(report_count()-1)
			hud.buttons.clear()
			hud.queue_redraw()
		return
	if deck_panel:
		_deck_action(key)
		return
	if recruiting:
		_recruit_action(key)
		return
	if not fire_order.is_empty():
		if key=="Confirm shot":
			_confirm_fire()
		elif key=="Cancel shot":
			fire_order = {}
			hud.buttons.clear()
			hud.queue_redraw()
		return
	if DRAW_ACTIONS.has(key):
		_vote(DRAW_ACTIONS[key])
		return
	if key=="Rematch" and session and finished():
		session.request_rematch()
		return
	if finished() and key not in ["Restart","Leave fog","Leave"]:
		return
	if passing:
		if key == "Ready":
			_take_seat()
		return
	if game is Plan and not help and key not in ["Host Online","Join Online","Host","Join","Host DTLS"]:
		_deployment_action(key)
		return
	if fog and key in ["Host","Join","Host Online","Join Online","Host DTLS"]:
		return
	if key in ["Repair","Replenish","Recover"]:
		if not input_enabled() or help or sight_mode or selected<0 or game.economy.is_empty():
			return
		message = game.recovery_error(selected)
		if has_pending_move() or rotate_mode or dragging:
			message = "Finish or cancel the preview first"
		elif message=="Spawn not controlled":
			message = "Recovery needs a friendly zone with a spawn"
		if message=="":
			recovery_review = true
			hud.buttons.clear()
		hud.queue_redraw()
		return
	if key in ["Board","Unload","Exit squad","Swap"]:
		_select_transfer(key)
		return
	if key in ["Aim","Sight"] and transfer!="":
		return
	if key == "Aim" and not help:
		set_sight(aim==null,true)
		return
	if key == "Sight" and not help:
		set_sight(not sight_mode or aim!=null)
		return
	if key=="Fire":
		_prepare_fire()
		return
	if WEAPON_KEYS.has(key):
		var forecast := pinned_volley()
		if forecast:
			forecast.choose(WEAPON_KEYS[key])
			hud.queue_redraw()
		return
	if key == "Unpin" and aim and sight_pin!=Rules.NONE:
		sight_pin = Rules.NONE
		hover = Rules.NONE
		update_sight()
		hud.queue_redraw()
		return
	if aim and key == "Next target":
		var targets := aim.contacts.keys()
		if not targets.is_empty():
			sight_pin = targets[(targets.find(sight_pin)+1)%targets.size()]
			update_sight()
			hud.queue_redraw()
		return
	if sight_mode and not aim and key == "Observer":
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
	if not game is Plan and not input_enabled() and key not in ["Controls","Resume","Home","Leave"] and not finished():
		return
	match key:
		"Decks":
			if crossings and not session and not fog and not entering_code and online_seat<0:
				_show_deck(game.config,0,false)
		"Reinforcements": _open_recruitment()
		"Network fog":
			if not session and not fog:
				network_fog = not network_fog
		"Fog drill":
			if game is Plan:
				_deployment_action(key)
			elif not session and not fog and online_seat < 0 and not entering_code:
				_start_fog()
		"Leave fog":
			if fog and crossings:
				_local_setup()
				return
			if fog:
				fog = null
				help = false
				_replace_board(local_game)
				_restore_record()
				local_game = null
				choose(local_selection)
				reset_camera()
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
			if has_pending_move():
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
			if crossings:
				_local_setup([],fog!=null)
				return
			if fog:
				_start_fog()
				return
			_local_decks = false
			_replace_board(Battle.new(_preset.duplicate(true)))
			record = MatchRecord.new(game)
			hud.buttons.clear()
			help = false
			choose(0)
			reset_camera()
	hud.queue_redraw()

func _balance_input(e: InputEvent) -> void:
	var key := ""
	if e is InputEventKey and e.pressed and not e.echo:
		match e.keycode:
			KEY_ESCAPE: key = "Leave"
			KEY_LEFT,KEY_PAGEUP: key = "Previous"
			KEY_RIGHT,KEY_PAGEDOWN: key = "Next"
	elif e is InputEventMouseButton and e.pressed:
		match e.button_index:
			MOUSE_BUTTON_LEFT: key = hud.hit(e.position)
			MOUSE_BUTTON_WHEEL_UP: key = "Previous"
			MOUSE_BUTTON_WHEEL_DOWN: key = "Next"
	match key:
		"Leave": leave_session()
		"Previous": balance_page = maxi(0,balance_page-1)
		"Next":
			if (balance_page+1)*BALANCE_ROWS<session.differences.size():
				balance_page += 1
		"Use guest","Use host": session.choose_balance(key=="Use guest")
		"Accept host": session.confirm_balance()
	hud.queue_redraw()

func _input(e: InputEvent) -> void:
	if session and session.review!=Session.Review.NONE:
		_balance_input(e)
		return
	if report_panel:
		if e is InputEventKey and e.pressed and not e.echo:
			match e.keycode:
				KEY_ESCAPE,KEY_F4: action("Close")
				KEY_PAGEUP,KEY_LEFT: action("Earlier")
				KEY_PAGEDOWN,KEY_RIGHT: action("Later")
				KEY_R: action("Refresh")
		elif e is InputEventMouseButton and e.pressed:
			if e.button_index==MOUSE_BUTTON_LEFT:
				action(hud.hit(e.position))
			elif report_panel.tab=="Timeline":
				if e.button_index==MOUSE_BUTTON_WHEEL_UP:
					action("Earlier")
				elif e.button_index==MOUSE_BUTTON_WHEEL_DOWN:
					action("Later")
		elif e is InputEventMouseMotion:
			hud.queue_redraw()
		return
	if e is InputEventKey and e.pressed and not e.echo and e.keycode==KEY_F4 and not e.alt_pressed:
		action("Report")
		return
	if deck_panel:
		if e is InputEventKey and e.pressed and not e.echo:
			action(deck_panel.shortcut(e.keycode))
		elif e is InputEventMouseButton and e.pressed and e.button_index==MOUSE_BUTTON_LEFT:
			action(hud.hit(e.position))
		elif e is InputEventMouseMotion:
			hud.queue_redraw()
		return
	if game is Plan and not help and not passing:
		_deployment_input(e)
		return
	if recruiting:
		if e is InputEventKey and e.pressed and not e.echo:
			match e.keycode:
				KEY_ESCAPE,KEY_B: action("Cancel")
				KEY_ENTER,KEY_KP_ENTER: action("Recruit")
				KEY_P: action("Passenger")
				KEY_LEFT,KEY_RIGHT: action(game.terrain.homes[1-recruit_spawn])
				KEY_1,KEY_2,KEY_3,KEY_4,KEY_5,KEY_6,KEY_7,KEY_8,KEY_9:
					var index: int = e.keycode-KEY_1
					if index<game.config.roster.size():
						action(game.config.roster[index].code)
		elif e is InputEventMouseButton and e.pressed and e.button_index==MOUSE_BUTTON_LEFT:
			action(hud.hit(e.position))
		elif e is InputEventMouseMotion:
			hud.queue_redraw()
		return
	if recovery_review or not fire_order.is_empty() or finished():
		if e is InputEventKey and e.pressed and not e.echo:
			if finished():
				if session and e.keycode==KEY_ESCAPE:
					action("Leave")
				elif e.keycode==KEY_R:
					action("Rematch" if session else "Restart")
			elif e.keycode in [KEY_ENTER,KEY_KP_ENTER]:
				action("Start recovery" if recovery_review else "Confirm shot")
			elif e.keycode in [KEY_ESCAPE,KEY_BACKSPACE]:
				action("Cancel" if recovery_review else "Cancel shot")
		elif e is InputEventMouseButton and e.pressed and e.button_index==MOUSE_BUTTON_LEFT:
			action(hud.hit(e.position))
		elif e is InputEventMouseMotion:
			hud.queue_redraw()
		return
	if passing:
		if e is InputEventKey and e.pressed and not e.echo and e.keycode in [KEY_ENTER,KEY_KP_ENTER]:
			_take_seat()
		elif e is InputEventMouseButton and e.pressed and e.button_index == MOUSE_BUTTON_LEFT and hud.hit(e.position) == "Ready":
			_take_seat()
		return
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
		if not help and e.pressed and e.keycode in [KEY_L,KEY_G]:
			action("Sight" if e.keycode==KEY_L else "Aim")
			return
		if sight_mode and e.pressed and e.keycode==KEY_ESCAPE:
			set_sight(false)
			return
		if e.pressed and e.keycode in [KEY_ESCAPE,KEY_F1]:
			if e.keycode == KEY_ESCAPE and not help and (dragging or rotate_mode or has_pending_move()):
				cancel()
			else:
				action("Controls")
			return
		if help:
			return
		if sight_mode and e.pressed and e.keycode not in [KEY_HOME,KEY_Q,KEY_E]:
			if e.keycode == KEY_TAB:
				action("Next target" if aim else "Observer")
			elif aim and e.keycode==KEY_X:
				action("Fire")
			elif aim and e.keycode in [KEY_0,KEY_1,KEY_2,KEY_3]:
				var keys: Array = WEAPON_SHORTCUTS.get(aim.shooter,[])
				var index: int = e.keycode-KEY_0
				if index<keys.size():
					action(keys[index])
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
			KEY_B: action("Reinforcements")
			KEY_R: action("Recover")
			KEY_P:
				if can_board():
					action("Swap" if transfer=="board" else "Board")
				else:
					action("Exit squad" if e.shift_pressed else "Unload")
			KEY_SPACE: action("End turn")
			KEY_ENTER,KEY_KP_ENTER: confirm()
			KEY_BACKSPACE: cancel()
			KEY_HOME: reset_camera()
			KEY_F3:
				if not fog:
					diagnostics = not diagnostics
			KEY_Q: yaw += PI/3
			KEY_E: yaw -= PI/3
		update_camera()
	if e is InputEventMouseButton:
		if not e.pressed:
			if e.button_index == MOUSE_BUTTON_RIGHT and dragging:
				dragging = false
				if not help and not hud.blocked(e.position) and pending_repeat and e.position.distance_to(start_pixel)<5 and pick(e.position)==previous_hex:
					confirm()
				elif route.size()==1 and game.can_act(selected):
					var ally: int = game.occupied.get(route[0],-1)
					if _empty_transport(ally):
						preview_goal(route[0])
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
		if transfer in ["unload","exit"] and e.button_index in [MOUSE_BUTTON_LEFT,MOUSE_BUTTON_RIGHT]:
			if p==transfer_dest and p!=Rules.NONE:
				confirm()
			else:
				preview_goal(p)
			return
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
