extends RefCounted

## A frozen report can be read while the network continues to poll.
const Hud := preload("res://view/hud.gd")
const Record := preload("res://reports/match_record.gd")
const Export := preload("res://reports/export.gd")
const TABS := ["Overview","Units","Timeline","Performance"]
const PAGE := 10
const STRIPE := Color("172e32")
var data: Dictionary
var tab := "Overview"
var page := 0
var include_events := false
var include_metrics := false
var notice := ""
var _x: float
var _y: float

var match_index := 0
var match_count := 1

func _init(record: Record,index: int = 0,total: int = 1) -> void:
	match_index = index
	match_count = total
	refresh(record)

func refresh(record: Record) -> void:
	data = record.snapshot()
	page = maxi(0,pages()-1)
	notice = ""

func pages() -> int:
	return maxi(1,ceili(data.events.size()/float(PAGE)))

func selected() -> Dictionary:
	return Export.select(data,include_events,include_metrics)

func action(key: String,record: Record) -> void:
	match key:
		"Refresh": refresh(record)
		"Earlier": page = maxi(page-1,0)
		"Later": page = mini(page+1,pages()-1)
		"Event log":
			include_events = not include_events
			notice = ""
		"Metrics":
			include_metrics = not include_metrics and not data.metrics.is_empty()
			notice = ""
		"Start sampling","Stop sampling":
			if not record.stopped:
				record.metrics.sampling = key=="Start sampling"
				refresh(record)
		"Save JSON","Save CSV":
			var name := Export.save(selected(),key=="Save CSV")
			notice = "Saved in user://reports/   "+name if name!="" else "Save failed. Check free space and write access."
		"Open folder":
			if OS.shell_open(ProjectSettings.globalize_path(Export.DIRECTORY))!=OK:
				notice = "Could not open user://reports/."
		_:
			if key in TABS:
				tab = key

func _text(h: Hud,x: int,y: int,s: String,tint: Color = Hud.PAPER,pt: int = 17) -> void:
	h.label(_x+x,_y+y,s,pt,tint)

func _cell(h: Hud,x: int,y: int,s: String,tint: Color = Hud.PAPER) -> void:
	h.label(_x+x,_y+y,s,16,tint,true)

func _color(side: String) -> Color:
	return Hud.CYAN if side=="Blue" else Hud.BAD

func _time(seconds: int) -> String:
	return "%d:%02d" % [floori(seconds/60.0),seconds%60]

func _turn(key: String) -> String:
	return "Turn %d" % data.match[key] if data.match.has(key) else "—"

func draw(h: Hud,record: Record) -> void:
	_x = (h.size.x-1080)/2
	_y = (h.size.y-740)/2
	h.panel(0,0,h.size.x,h.size.y,Color("081517"))
	h.panel(_x,_y,1080,740,Hud.INK)
	h.panel(_x,_y,1080,4,Hud.LIME)
	var meta: Dictionary = data.match
	var title := "MATCH REPORT" if match_count==1 else "MATCH %d / %d" % [match_index+1,match_count]
	if meta.get("test",false):
		title = "TEST   /   T%d" % meta.restored_turn
		if meta.has("balance_revision"):
			title += "   R%d" % meta.balance_revision
	_text(h,32,41,title+"    /    "+meta.map.to_upper(),Hud.LIME,21)
	if match_index>0:
		h.button(_x+442,_y+22,154,"Previous match")
	if match_index+1<match_count:
		h.button(_x+606,_y+22,132,"Next match")
	_text(h,32,69,"%s view    •    %s    •    %s    •    Rules %d" % [meta.perspective,
		"Fog" if meta.fog else "Full visibility",meta.build,meta.rules],Hud.MUTE,16)
	if meta.outcome=="In progress":
		h.button(_x+748,_y+22,126,"Refresh")
	h.button(_x+888,_y+22,160,"Close",false,"   F4")
	for i in TABS.size():
		h.button(_x+32+168*i,_y+94,156,TABS[i],tab==TABS[i])
	_text(h,728,121,"Turn %d   /   %s   /   %s" % [meta.turn,_time(meta.seconds),meta.outcome],Hud.CYAN,16)
	match tab:
		"Overview": _overview(h)
		"Units": _units(h)
		"Timeline": _timeline(h)
		"Performance": _performance(h,record)
	h.panel(_x+32,_y+588,1016,1,Hud.LINE)
	_text(h,32,619,"LOCAL EXPORT    /    Overview and units included. Choose any extras before saving.",Hud.MUTE,16)
	h.button(_x+32,_y+637,166,"Event log",include_events,"   ON" if include_events else "   OFF")
	if not data.metrics.is_empty():
		h.button(_x+212,_y+637,160,"Metrics",include_metrics,"   ON" if include_metrics else "   OFF")
	h.button(_x+728,_y+637,154,"Save JSON")
	h.button(_x+894,_y+637,154,"Save CSV",true)
	if notice.begins_with("Saved"):
		h.button(_x+560,_y+637,154,"Open folder")
	var tip := "Frozen preview. Play continues online. Refresh for new events." if meta.outcome=="In progress" else "Save before leaving. Local restart also clears unsaved reports."
	_text(h,32,712,notice if notice!="" else tip,Hud.AMBER if notice!="" else Hud.MUTE,16)

func _overview(h: Hud) -> void:
	var meta: Dictionary = data.match
	_text(h,32,181,"BATTLE",Hud.MUTE)
	_text(h,184,181,"First move    "+meta.first_side)
	_text(h,418,181,"First contact    "+_turn("first_contact"))
	_text(h,720,181,"First hit    "+_turn("first_hit"))
	var labels := ["HP dealt","HP taken","Kills","Losses","CMD kills","Steps seen"]
	var keys := ["damage","taken","kills","losses","command_kills","steps"]
	for i in labels.size():
		_cell(h,244+142*i,225,labels[i],Hud.MUTE)
	for i in 2:
		var side: String = Record.SIDES[i]
		var y := 239+57*i
		h.panel(_x+32,_y+y,1016,51,STRIPE)
		h.panel(_x+32,_y+y,4,51,_color(side))
		_text(h,52,y+33,side,_color(side),21)
		for j in keys.size():
			_cell(h,244+142*j,y+32,str(data.sides[side].get(keys[j],"—")))
	var funds: Dictionary = data.economy
	if not funds.is_empty():
		_text(h,32,389,"YOUR ECONOMY",Hud.LIME)
		_text(h,256,389,"First purchase    "+_turn("first_purchase"))
		_text(h,612,389,"First out of stock    "+str(funds.get("first_exhausted","—")))
		var titles := ["Deployment","Opening reserve","Income","Reinforcements","Recovery","Credits left"]
		if meta.has("restored_turn"):
			titles[0] = "Setup turn" if meta.get("sandbox",false) else "Restored turn"
		var values := [funds.get("deployment_cost",meta.get("restored_turn")),funds.opening_credits,funds.income,funds.reinforcement_cost,funds.recovery_cost,funds.credits]
		for i in titles.size():
			var x := 32+i*171
			h.panel(_x+x,_y+408,161,84,STRIPE)
			_text(h,x+16,436,titles[i],Hud.MUTE,16)
			_text(h,x+16,476,str(values[i]),Hud.LIME,26)
		_text(h,32,526,"Held zones     "+funds.zones)
	else:
		_text(h,32,404,"SHARED INFORMATION" if meta.perspective=="Shared" else "RIDGE PASS",Hud.LIME)
		var message := "Shared reports omit both players’ finances." if meta.perspective=="Shared" else "This training map has no credits or reinforcements."
		_text(h,32,445,message)
		if meta.perspective=="Shared" and meta.fog:
			_text(h,32,483,"Only turn endings and direct hits are shared. Artillery and sightings stay private.")
	var note: String = meta.get("reason","")
	if meta.fog and meta.perspective!="Shared":
		note += ("    /    " if note!="" else "")+meta.damage_scope
	if note.is_empty():
		note = "Damage counts HP removed. First contact is the first visible enemy in your seat’s view."
	_text(h,32,563,note,Hud.MUTE,16)

func _units(h: Hud) -> void:
	var titles := ["Side","Type","Start","Arrivals","Steps","Volleys","HP dealt","HP / volley","Kills","CMD kills","HP taken","Lost"]
	var fields := ["side","unit","deployed","arrivals","steps","shots","damage","hp_per_volley","kills","command_kills","taken","losses"]
	var xs := [76,150,219,299,381,462,554,655,739,819,917,1008]
	for i in titles.size():
		_cell(h,xs[i],179,titles[i],Hud.MUTE)
	for i: int in data.units.size():
		var stats: Dictionary = data.units[i]
		var y := 206+25*i
		if i%2==0:
			h.panel(_x+32,_y+y-20,1016,24,STRIPE)
		for j in fields.size():
			_cell(h,xs[j],y,str(stats.get(fields[j],"—")),_color(stats.side) if j<2 else Hud.PAPER)
	if data.units.is_empty():
		_text(h,32,238,"No units to report from this perspective yet.",Hud.MUTE)
	var scope: String = data.match.get("damage_scope","Only observed steps count.")
	_text(h,32,565,scope+"  CMD kills are included in kills. A dash means unavailable.",Hud.MUTE,16)

func _detail(row: Dictionary) -> String:
	match row.event:
		"recovery":
			var price := "    /    %d cr" % -row.change if row.has("change") else ""
			return "%d → %d HP%s" % [row.before,row.remaining,price]
		"hit","friendly fire":
			var source := "    /    by "+str(row.shooter) if row.has("shooter") else ""
			return "%d → %d HP%s%s" % [row.before,row.remaining,"    /    Destroyed" if row.remaining==0 else "",source]
		"income","spending","opening","control":
			return "%+d    /    %d credits    /    %s" % [row.change,row.credits,row.zones]
		"turn end": return _time(row.seconds)
		"deployed","spotted","turned": return "Facing "+str(row.facing) if row.has("facing") else ""
		"hidden": return "No observed action"
	return ""

func _timeline(h: Hud) -> void:
	var labels := ["Turn","Side","Event","Unit","Hex","Result"]
	var xs := [46,125,236,404,492,584]
	for i in labels.size():
		_text(h,xs[i],177,labels[i],Hud.MUTE,16)
	var start := page*PAGE
	for i in range(start,mini(start+PAGE,data.events.size())):
		var row: Dictionary = data.events[i]
		var y := 211+(i-start)*31
		if i%2==0:
			h.panel(_x+32,_y+y-21,1016,30,STRIPE)
		var event := "Took a hit" if row.event=="hit" else str(row.event).capitalize()
		var values := [row.turn,row.side,event,row.get("unit",""),row.get("hex",""),_detail(row)]
		for j in values.size():
			_text(h,xs[j],y,str(values[j]),_color(row.side) if j==1 else Hud.PAPER,16)
	if data.events.is_empty():
		_text(h,46,229,"No shared events yet.",Hud.MUTE)
	_text(h,32,553,"Page %d of %d    /    %d recorded events" % [page+1,pages(),data.events.size()],Hud.MUTE)
	if page>0:
		h.button(_x+756,_y+523,138,"Earlier")
	if page+1<pages():
		h.button(_x+910,_y+523,138,"Later")

func _performance(h: Hud,record: Record) -> void:
	var sampling := record.metrics.sampling
	_text(h,32,187,"LOCAL SAMPLING    /    "+("ON" if sampling else "OFF"),Hud.LIME if sampling else Hud.MUTE)
	if not record.stopped:
		h.button(_x+828,_y+159,220,"Stop sampling" if sampling else "Start sampling",sampling)
	var tip := "Close the report to sample play. Reopen it to see results. No extra network traffic."
	if record.stopped:
		tip = "Sampling has ended." if not data.metrics.is_empty() else "No samples. Start sampling during your next match to collect measurements."
	_text(h,32,225,tip,Hud.MUTE,16)
	var metrics: Dictionary = data.metrics
	var titles := ["Frames","Mean FPS","Mean frame (ms)","Slowest frame (ms)","Frames over 16.67 ms","Peak static memory (MiB)",
		"Accepted orders","Mean order (ms)","Slowest order (ms)","Network samples","Mean RTT (ms)","Peak RTT (ms)","Mean loss (%)"]
	var keys := ["frames","fps","frame_ms","slowest_ms","over_16_67_ms","peak_static_mib",
		"accepted_orders","mean_order_ms","max_order_ms","network_samples","rtt_ms","peak_rtt_ms","loss_percent"]
	for i in keys.size():
		var x := 32 if i<6 else 552
		var y := 248+(i if i<6 else i-6)*36
		h.panel(_x+x,_y+y,496,33,STRIPE)
		_text(h,x+16,y+23,titles[i],Hud.MUTE,16)
		_text(h,x+329,y+23,str(metrics.get(keys[i],"—")),Hud.CYAN)
	var timing := "Order time runs from submit to confirmation. It includes the network round trip for the guest."
	if record.fog and record.seat<0:
		timing = "Shared fog omits order counts and timings to protect hidden actions."
	_text(h,32,537,timing,Hud.MUTE,16)
	_text(h,32,565,"RTT and loss are sampled ENet estimates. A dash means no sample is available.",Hud.MUTE,16)
