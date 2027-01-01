extends RefCounted

const Hud := preload("res://view/hud.gd")
const Editor := Hud.Session.Room.Editor
const Edit := Editor.Edit
const TuningPanel := preload("res://view/tuning_panel.gd")
const Console := preload("res://view/sandbox_console.gd")
var console: Console
var balance: TuningPanel
var board: Editor
var side: int
var card := -1
var selected := -1
var typing := ""
var digits := ""
var notice := ""

func _init(state: Editor,owner: int) -> void:
	board = state
	balance = TuningPanel.new(state)
	console = Console.new(balance)
	side = owner

func changed(message: String) -> void:
	balance.sync(message)
	console.response = ""
	console.error = ""
	notice = message
	typing = ""
	if selected>=0 and board.units[selected].is_empty():
		selected = -1

func action(host: Node,key: String) -> void:
	if console.opened and key!="Balance":
		match key:
			"Close": console.opened = false
			"Run":
				notice = ""
				var edit := console.submit(host.hover)
				if not edit.is_empty():
					_send(host,edit)
			_: return
		host.hud.buttons.clear()
		host.hud.queue_redraw()
		return
	if balance.opened or key=="Balance":
		console.opened = false
		typing = ""
		balance.action(host,key)
		host.hud.buttons.clear()
		host.hud.queue_redraw()
		return
	var link: Hud.Session = host.session
	var u := board.units[selected] if selected>=0 else {}
	var op: Array = []
	if key=="":
		return
	if key=="Apply" and typing!="" and digits!="":
		if typing=="Credits":
			op = [Edit.FUNDS,side,int(digits)]
		elif selected>=0:
			op = [Edit.HEALTH if typing=="HP" else Edit.RELOAD,selected,int(digits)]
	typing = ""
	notice = ""
	match key:
		"Console":
			console.opened = true
			host.hud.buttons.clear()
		"Home": host.reset_camera()
		"Leave":
			if link:
				host.leave_session()
			else:
				host.sandbox_panel = null
				host._local_setup(host._local_picks,host.deploy_fog)
			return
		"Run TEST":
			if not link:
				host._run_test(board)
			return
		"Ready","Unready":
			if link:
				op = [Edit.READY,int(key=="Ready")]
		"First": op = [Edit.FIRST,1-board.team]
		"Blue","Red":
			side = board.color_id(Editor.SIDE_NAMES.find(key))
			selected = -1
		"Clear":
			card = -1
			selected = -1
		"Credits","HP","Reload":
			typing = key
			digits = ""
		"Rotate":
			if selected>=0:
				op = [Edit.FACE,selected,(u.facing+1)%6]
		"Remove":
			if selected>=0:
				op = [Edit.ERASE,selected]
		"Switch side":
			if selected>=0:
				op = [Edit.SIDE,selected,1-u.team]
		"Passenger": selected = board.passenger(selected)
		"Carrier": selected = u.aboard
		_:
			var index := Editor.Deck.catalogue(board.config.roster).find(key)
			if index>=0:
				card = index
				selected = -1
	if not op.is_empty():
		_send(host,op)
	host.hud.queue_redraw()

func _send(host: Node,op: Array) -> void:
	if host.session:
		notice = host.session.room.change(host.session,op)
	else:
		host._sandbox_changed(board.edit(0,op))

func click(host: Node,pixel: Vector2) -> void:
	var hud: Hud = host.hud
	var key := hud.hit(pixel)
	if key!="":
		if key=="Console":
			host.hover = Editor.NONE
		action(host,key)
		return
	if pixel.y<82 or pixel.y>hud.size.y-74 or Rect2(14,96,264,588).has_point(pixel) \
			or (selected>=0 and Rect2(hud.size.x-284,96,270,440).has_point(pixel)):
		return
	typing = ""
	notice = ""
	var p: Vector2i = host.pick(pixel)
	var id := hud.unit_hit(pixel,board.occupied.get(p,-1))
	if id>=0:
		p = board.units[id].pos
	var loadable: bool = id>=0 and board.units[id].code=="IFV" and board.passenger(id)<0
	if card>=0 and (id<0 or (loadable and not board.config.roster[card].vehicle)):
		_send(host,[Edit.PLACE,side,card,p.x,p.y,board.terrain.inward(side),int(board.config.roster[card].hp),0])
	elif selected>=0 and (id<0 or (loadable and not board.units[selected].vehicle)):
		_send(host,[Edit.MOVE,selected,p.x,p.y])
	else:
		selected = id
		card = -1
	hud.queue_redraw()

func _console_input(host: Node,e: InputEvent) -> void:
	if e is InputEventKey and e.pressed:
		if e.keycode in [KEY_F8,KEY_ESCAPE,KEY_F7,KEY_ENTER,KEY_KP_ENTER]:
			if not e.echo:
				match e.keycode:
					KEY_F8,KEY_ESCAPE: action(host,"Close")
					KEY_F7: action(host,"Balance")
					_: action(host,"Run")
		else:
			console.type_key(e)
	elif e is InputEventMouse:
		var click_left: bool = e is InputEventMouseButton and e.pressed and e.button_index==MOUSE_BUTTON_LEFT and not e.double_click
		if e.position.y<Console.TOP or e.position.y>=host.hud.size.y-Console.FOOT:
			# Moving to Run must never pick a new target underneath the panel.
			host.hover = Editor.NONE
			if click_left:
				action(host,host.hud.hit(e.position))
		else:
			if e is InputEventMouseMotion:
				host._camera_drag(e)
			elif e is InputEventMouseButton and e.pressed and e.button_index in [MOUSE_BUTTON_WHEEL_UP,MOUSE_BUTTON_WHEEL_DOWN]:
				host._camera_wheel(e)
			host.hover = host.pick(e.position)
			if click_left:
				console.insert_hex(host.hover)
	host.hud.queue_redraw()

func handle(host: Node,e: InputEvent) -> void:
	if console.opened:
		_console_input(host,e)
		return
	if balance.opened:
		balance.handle(host,e)
		return
	if e is InputEventKey and e.pressed and not e.echo and e.keycode in [KEY_F7,KEY_F8]:
		action(host,"Balance" if e.keycode==KEY_F7 else "Console")
		return
	if e is InputEventKey and e.pressed and not e.echo:
		if typing!="":
			if e.keycode in [KEY_ENTER,KEY_KP_ENTER]:
				action(host,"Apply")
			elif e.keycode==KEY_ESCAPE:
				typing = ""
			elif e.keycode==KEY_BACKSPACE:
				digits = digits.left(-1)
			elif e.unicode>=48 and e.unicode<=57 and digits.length()<10:
				digits += String.chr(e.unicode)
		elif not host._camera_key(e.keycode):
			if e.keycode>=KEY_1 and e.keycode<KEY_1+board.config.roster.size():
				action(host,board.config.roster[e.keycode-KEY_1].code)
			elif e.keycode==KEY_ESCAPE:
				action(host,"Clear")
			elif e.keycode==KEY_DELETE:
				action(host,"Remove")
			elif e.keycode==KEY_F:
				action(host,"Rotate")
	elif e is InputEventMouseMotion:
		host._camera_drag(e)
		host.hover = host.pick(e.position)
	elif e is InputEventMouseButton and e.pressed:
		if e.button_index in [MOUSE_BUTTON_WHEEL_UP,MOUSE_BUTTON_WHEEL_DOWN]:
			host._camera_wheel(e)
		elif e.button_index==MOUSE_BUTTON_RIGHT:
			action(host,"Clear")
		elif e.button_index==MOUSE_BUTTON_LEFT and not e.double_click:
			click(host,e.position)
	host.hud.queue_redraw()

func _number(h: Hud,x: float,y: float,key: String,value: int) -> void:
	h.button(x,y,232,key,typing==key,"     "+(digits+"_" if typing==key else str(value)))

func _details(h: Hud,x: float) -> void:
	var u := board.units[selected]
	var color: Color = Hud.Field.TEAMS[board.color_id(u.team)]
	h.panel(x,96,270,440,Hud.INK)
	x += 19
	h.label(x,133,board.side_name(u.team)+"   /   "+u.code,22,color)
	h.label(x,160,"Aboard IFV" if u.has("aboard") else board.label(u.pos)+"    /    Facing "+Hud.COMPASS[u.facing],16)
	_number(h,x,181,"HP",u.hp)
	if board.can_reload(u.code):
		_number(h,x,234,"Reload",u.reload)
		h.label(x,298,"Friendly turns until ready",15,Hud.MUTE)
	h.button(x,314,232,"Rotate",false,"    F")
	if u.has("aboard"):
		h.button(x,367,232,"Carrier")
	else:
		h.button(x,367,232,"Switch side")
	var rider := board.passenger(selected)
	if rider>=0:
		h.button(x,420,232,"Passenger",false,"    "+board.units[rider].code)
	h.button(x,473,232,"Remove",false," + passenger" if rider>=0 else "    Del")

func draw(h: Hud) -> void:
	if balance.opened:
		balance.draw(h)
		return
	var w := h.size.x
	var bottom := h.size.y-74
	var link: Hud.Session = h.host.session
	var px: float = h.size.y/h.host.cam.size
	h._draw_landmarks(board,px)
	var hover: Vector2i = h.host.hover
	if board.cells.has(hover):
		h.hex(hover,Color(Hud.CYAN,0.12),Hud.CYAN)
	for p: Vector2i in board.occupied:
		var id: int = board.occupied[p]
		var u := board.units[id]
		var at := h.screen(p)
		var focus: bool = selected==id or (selected>=0 and board.units[selected].get("aboard")==id)
		var tint: Color = Hud.LIME if focus else Hud.Field.TEAMS[board.color_id(u.team)]
		if focus:
			h.hex(p,Color(tint,0.15),tint,3)
		if px<22:
			h._overview_dot(at,px,tint)
			continue
		var dir := h.heading(p,u.facing)
		h.draw_line(at,at+dir*px*0.68,tint,4)
		var rect := Rect2(at-Vector2(31,13),Vector2(62,26))
		h.markers[id] = rect
		h.draw_rect(rect,Hud.INK)
		h.draw_rect(rect,tint,false,2)
		h.label(at.x,at.y+5,u.code+(" +" if board.passenger(id)>=0 else ""),14,tint,true)
	if console.opened:
		console.draw(h,notice)
		return
	h.panel(0,0,w,82,Hud.INK)
	h.label(27,34,"SANDBOX    /    TURN %d" % board.turn,19,Hud.AMBER)
	var fog: bool = link.fog if link else h.host.deploy_fog
	h.label(27,60,board.terrain.preset.name+"    /    "+("Fog during play" if fog else "Full visibility"),15,Hud.MUTE)
	h.button(359,20,176,"First",false,"    "+board.side_name(board.team))
	h.button(550,20,104,"Home")
	var offer := board.tuning.author>=0
	h.button(670,20,202,"Balance",offer,"   /   Review" if offer else "    F7")
	if link:
		var seat := link.seat
		h.label(w-503,36,"You play "+board.side_name(seat),16,Hud.CYAN)
		h.label(w-503,61,"Opponent ready" if board.ready[1-seat] else "Opponent editing",15,Hud.MUTE)
		if link.room.waiting or not link.room.pending.is_empty():
			h.label(w-244,48,"Syncing…",17,Hud.CYAN,true)
		elif offer:
			h.label(w-244,48,"Offer pending",16,Hud.AMBER,true)
		else:
			h.button(w-326,20,164,"Unready" if board.ready[seat] else "Ready",not board.ready[seat])
	else:
		h.button(w-326,20,164,"Run TEST",true)
	h.button(w-147,20,120,"Leave")
	h.panel(14,96,264,588,Hud.INK)
	for i in 2:
		var name: String = Editor.SIDE_NAMES[i]
		h.button(30+121*i,114,111,name,board.side_name(side)==name)
	_number(h,30,169,"Credits",board.funds[side])
	h.label(30,242,"Place units    /    Free",17,Hud.MUTE)
	for i in board.config.roster.size():
		var spec: Dictionary = board.config.roster[i]
		var rect := Rect2(30,255+i*47,232,41)
		h.buttons[spec.code] = rect
		h.draw_rect(rect,Hud.LIME if card==i else Hud.LINE if rect.has_point(h.get_local_mouse_position()) else Color("213336"))
		h.label(42,rect.position.y+26,"%d    %s" % [i+1,"Howitzer" if spec.code=="SPG" else spec.name],16,Hud.INK if card==i else Hud.PAPER)
	if selected>=0:
		_details(h,w-284)
	h.panel(0,bottom,w,74,Hud.INK)
	var tip := "Pick a type to place units or click a piece to edit it.    /    WASD to pan    /    Wheel to zoom"
	if offer:
		tip = "F7    /    Review the proposed balance. Changing the setup cancels the offer."
	elif typing!="":
		tip = "Type a number for "+typing+".    /    Enter to apply    /    Esc to cancel"
	elif selected>=0 or card>=0:
		tip = ("Click to move" if selected>=0 else "Click to place")+"    /    Move infantry onto an IFV to load    /    Right click to clear"
	h.label(28,bottom+29,tip,17,Hud.PAPER)
	var last: String = board.history.back() if not board.history.is_empty() else "Both players can edit either army. Changes clear readiness." if link else "Select a value to type a new number."
	h.label(28,bottom+55,notice if notice!="" else last,15,Hud.BAD if notice!="" else Hud.MUTE)
	h.button(w-335,bottom+16,158,"Console",false,"    F8")
	if board.cells.has(hover):
		h.label(w-120,bottom+43,board.label(hover),18,Hud.CYAN,true)

static func review(h: Hud) -> void:
	var x := h.size.x/2-332
	var y := h.size.y/2-154
	var link: Hud.Session = h.host.session
	var asked: bool = link!=null and link.room.wants[1-link.seat]
	var sent: bool = link!=null and link.room.wants[link.seat]
	h.panel(0,0,h.size.x,h.size.y,Color("071113df"))
	h.panel(x,y,664,308,Hud.INK)
	h.label(x+31,y+52,"Edit request" if asked else "Edit this TEST",27,Hud.AMBER)
	h.label(x+31,y+101,"Editing reveals both armies and lets anyone change either side.",17)
	h.label(x+31,y+137,"Resuming resets movement, repairs, sightings and the report.",17)
	h.label(x+31,y+171,"Turn, HP, reloads, passengers and credits carry over.",17,Hud.MUTE)
	if link:
		h.label(x+31,y+207,"Both players must agree to open the editor and ready to resume.",16,Hud.CYAN)
		if asked and not sent:
			h.button(x+225,y+239,160,"Decline")
	h.button(x+31,y+239,160,"Cancel")
	if not link or link.room.allowed(link) and not link.room.waiting:
		h.button(x+407,y+239,225,("Withdraw" if sent else "Accept edit" if asked else "Request edit") if link else "Open editor",true)
