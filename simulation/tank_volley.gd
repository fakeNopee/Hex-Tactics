extends RefCounted

## Resolve one direct volley for both previews and committed attacks.
## No board reference survives construction.
const Rules := preload("res://simulation/match.gd")
const SCALE := 10000 # Two percentage factors, exact until the volley is summed.
enum Weapon { AUTO, AP, HE, MG, RIFLES, LIGHT_AT, MISSILE, AC }

class Round:
	var in_range: bool
	var reloading := false
	var min_range: int
	var max_range: int
	var nominal: int
	var cap: int
	var cover_percent: int
	var penetration: int
	var base: int
	var points: int # In ten-thousandths of an HP, after cover.
	var selected := false
	var signature: int

	func available() -> bool:
		return in_range and not reloading

var sector := ""
var armor := 0
var cover: int
var bearing: Vector2i # From the target to the attacker.
var defender_facing: int
var fire_facing: int
var hp: int
var remaining: int
var damage: int # Includes overkill.
var subtotal: int # In SCALE units, after any per-weapon rounding.
var ap: Round
var autocannon: Round
var he: Round
var mg: Round
var rifles: Round
var light_at: Round
var missile: Round
var shooter: String
var signature := 0
var _rounds: Array[Round]
var _rounding: String
var per_weapon: bool

static func _base(profile: Dictionary,penetration: int,resistance: int) -> int:
	if resistance<0:
		return int(profile.infantry)
	if penetration<resistance:
		return 0
	return mini(int(profile.cap),2+penetration-resistance)

## Bound unknown fire with the victim's weakest horizontal armor. Even
## from the rear, a shared MG cannot add damage against a tank.
static func damage_cap(config: Dictionary,code: String,victim: Dictionary) -> int:
	var weakest := -1
	if victim.vehicle:
		var armor_values: Dictionary = victim.armor
		weakest = mini(armor_values.front,mini(armor_values.side,armor_values.rear))
	var gun: Dictionary = config.tank_gun
	var common := _base(gun.mg,gun.mg.penetration,weakest)
	match code:
		"SCT": return _base(config.suppressed_rifles,config.suppressed_rifles.penetration,weakest)
		"ATGM":
			var missile_profile: Dictionary = config.atgm.missile
			var rifle_profile: Dictionary = config.atgm.rifles
			return maxi(_base(missile_profile,missile_profile.penetration,weakest),
				_base(rifle_profile,rifle_profile.penetration,weakest))
		"REC": return common
		"IFV": return common+int(config.autocannon.cap if victim.vehicle else config.autocannon.infantry)
		"INF","HAT":
			var gear: Dictionary = config.heavy_squad if code=="HAT" else config.squad
			return common+_base(gear.rifles,gear.rifles.penetration,weakest) \
				+_base(gear.light_at,gear.light_at.penetration,weakest)
		"MBT":
			var key := "cap" if victim.vehicle else "infantry"
			return common+maxi(gun.ap[key],gun.he[key])
	return 0

## Twice the Euclidean dot product in axial coordinates. Each facing is
## a unit vector. Use the actual bearing for armor, never a snapped heading.
static func _dot2(d: Vector2i,side: int) -> int:
	var axis: Vector2i = Rules.DIR[side]
	return (2*d.x+d.y)*axis.x+(2*d.y+d.x)*axis.y

static func armor_sector(d: Vector2i,facing: int) -> String:
	var dot := _dot2(d,facing)
	var length_squared := d.x*d.x+d.x*d.y+d.y*d.y
	if dot>=0 and dot*dot>=length_squared: # cos(60°) = 1/2
		return "front"
	if dot<0 and dot*dot>=3*length_squared: # cos(150°) = -sqrt(3)/2
		return "rear"
	return "side"

static func firing_direction(d: Vector2i,current: int) -> int:
	var best := current
	var high := _dot2(d,current)
	# Visit nearer rotations first, clockwise before counterclockwise.
	for step: int in [1,-1,2,-2,3]:
		var side := posmod(current+step,6)
		var score := _dot2(d,side)
		if score>high:
			high = score
			best = side
	return best

func _init(config: Dictionary,terrain: Rules.Terrain,origin: Vector2i,facing: int,target: Vector2i,
		unit: Dictionary,reloading: bool = false,code: String = "MBT") -> void:
	shooter = code
	bearing = origin-target
	defender_facing = unit.facing
	fire_facing = firing_direction(-bearing,facing)
	hp = int(unit.hp)
	if unit.vehicle:
		sector = armor_sector(bearing,defender_facing)
		armor = int(unit.armor[sector])
	cover = terrain.cover(target,unit.vehicle)
	_rounding = config.damage.rounding
	per_weapon = config.damage.per_weapon
	var gun: Dictionary = config.tank_gun
	var distance := Rules.distance(origin,target)
	if shooter in ["MBT","INF","REC","HAT","IFV"]:
		mg = _round(gun.mg,gun.mg,distance)
	if shooter=="SCT":
		rifles = _round(config.suppressed_rifles,config.suppressed_rifles,distance)
		_rounds = [rifles]
	elif shooter=="ATGM":
		missile = _round(config.atgm.missile,config.atgm.missile,distance)
		missile.reloading = reloading
		rifles = _round(config.atgm.rifles,config.atgm.rifles,distance)
		_rounds = [missile,rifles]
	elif shooter=="IFV":
		autocannon = _round(config.autocannon,config.autocannon,distance)
		_rounds = [autocannon,mg]
	elif shooter=="REC":
		_rounds = [mg]
	elif shooter in ["INF","HAT"]:
		var squad: Dictionary = config.heavy_squad if shooter=="HAT" else config.squad
		rifles = _round(squad.rifles,squad.rifles,distance)
		light_at = _round(squad.light_at,squad.light_at,distance)
		_rounds = [rifles,light_at,mg]
	else:
		ap = _round(gun.ap,gun,distance)
		he = _round(gun.he,gun,distance)
		ap.reloading = reloading
		he.reloading = reloading
		_rounds = [ap,he,mg]
	choose(Weapon.AUTO)

func _round(profile: Dictionary,limits: Dictionary,distance: int) -> Round:
	var result := Round.new()
	result.min_range = int(limits.min_range)
	result.max_range = int(limits.max_range)
	result.in_range = distance>=result.min_range and distance<=result.max_range
	if not result.in_range:
		return result
	result.nominal = int(profile.penetration)
	result.penetration = result.nominal
	result.cap = int(profile.cap)
	result.cover_percent = int(profile.cover_percent)
	result.signature = int(profile.signature)
	if profile.has("bonus_interval"):
		@warning_ignore("integer_division")
		result.penetration += (int(limits.max_range)-distance)/int(profile.bonus_interval)
	result.base = _base(profile,result.penetration,-1 if sector.is_empty() else armor)
	result.points = result.base*(SCALE-cover*result.cover_percent)
	return result

func _hp(points: int) -> int:
	return round_damage(points,SCALE,_rounding)

static func round_damage(points: int,scale: int,mode: String) -> int:
	var offset := scale>>1
	if mode=="down":
		offset = 0
	elif mode=="up":
		offset = scale-1
	@warning_ignore("integer_division")
	return (points+offset)/scale

## AP and HE use one physical gun. An exact tie favors AP. A manual
## choice can show an ineffective round without changing the other gun.
func choose(weapon: Weapon) -> void:
	match weapon:
		Weapon.AUTO:
			for shot in _rounds:
				shot.selected = shot.available() and shot.points>0
			if ap and ap.selected and he.selected:
				ap.selected = ap.points>=he.points
				he.selected = not ap.selected
		Weapon.AC:
			if not autocannon: return
			autocannon.selected = not autocannon.selected and autocannon.available()
		Weapon.AP:
			if not ap: return
			ap.selected = not ap.selected and ap.available()
			he.selected = false
		Weapon.HE:
			if not he: return
			he.selected = not he.selected and he.available()
			ap.selected = false
		Weapon.MISSILE:
			if not missile: return
			missile.selected = not missile.selected and missile.available()
		Weapon.MG:
			if not mg: return
			mg.selected = not mg.selected and mg.available()
		Weapon.RIFLES:
			if not rifles: return
			rifles.selected = not rifles.selected and rifles.available()
		Weapon.LIGHT_AT:
			if not light_at: return
			light_at.selected = not light_at.selected and light_at.available()
	_total()

func ammo() -> String:
	if autocannon:
		return "AC" if autocannon.selected else ""
	if not ap:
		return ""
	return "AP" if ap.selected else "HE" if he.selected else ""

func selection() -> Dictionary:
	if shooter=="SCT":
		return {"suppressed":rifles.selected}
	if missile:
		return {"missile":missile.selected,"rifles":rifles.selected}
	if rifles:
		return {"rifles":rifles.selected,"light_at":light_at.selected,"mg":mg.selected}
	return {"ammo":ammo(),"mg":mg.selected}

## Revalidate the exact selection. Never substitute a different weapon.
func select_order(order: Dictionary) -> bool:
	if shooter=="SCT":
		if not order.get("suppressed") is bool or not order.suppressed or not rifles.available() \
				or order.has("ammo") or order.has("mg") or order.has("rifles") or order.has("light_at") or order.has("missile"):
			return false
		rifles.selected = true
		_total()
		return true
	if missile:
		if not order.get("missile") is bool or not order.get("rifles") is bool or order.missile==order.rifles \
				or order.has("mg") or order.has("light_at") or order.has("ammo") \
				or (order.missile and not missile.available()) or (order.rifles and not rifles.available()):
			return false
		missile.selected = order.missile
		rifles.selected = order.rifles
		_total()
		return true
	if not order.get("mg") is bool or (order.mg and not mg.available()):
		return false
	if rifles:
		if order.has("ammo") or not order.get("rifles") is bool or not order.get("light_at") is bool \
				or not (order.rifles or order.light_at or order.mg) \
				or (order.rifles and not rifles.available()) or (order.light_at and not light_at.available()):
			return false
		rifles.selected = order.rifles
		light_at.selected = order.light_at
	elif autocannon:
		if order.get("ammo") not in ["","AC"] or (order.ammo=="AC" and not autocannon.available()) \
				or (order.ammo=="" and not order.mg) or order.has("rifles") or order.has("light_at"):
			return false
		autocannon.selected = order.ammo=="AC"
	elif shooter=="REC":
		# Use the vehicle packet's MG-only selection. Recon has no cannon.
		if order.get("ammo")!="" or not order.mg or order.has("rifles") or order.has("light_at"):
			return false
	else:
		if order.has("rifles") or order.has("light_at") or order.get("ammo") not in ["","AP","HE"] \
				or (order.ammo=="" and not order.mg) or (order.ammo=="AP" and not ap.available()) \
				or (order.ammo=="HE" and not he.available()):
			return false
		ap.selected = order.ammo=="AP"
		he.selected = order.ammo=="HE"
	mg.selected = order.mg
	_total()
	return true

## Check a visible enemy's possible results without assuming which
## weapons were fired. Only the tank's first two rounds are exclusive.
func can_leave(hp_after: int) -> bool:
	for mask in range(1,1<<_rounds.size()):
		if ap and (mask & 3)==3:
			continue
		var sum := 0
		for i in range(_rounds.size()):
			var shot := _rounds[i]
			if (mask & (1<<i)) and shot.available():
				sum += contribution(shot)
		if maxi(0,hp-_damage(sum))==hp_after:
			return true
	return false

func contribution(shot: Round) -> int:
	return _hp(shot.points) if per_weapon else shot.points

func _damage(sum: int) -> int:
	return sum if per_weapon else _hp(sum)

func _total() -> void:
	var sum := 0
	signature = 0
	for shot in _rounds:
		if shot.selected:
			sum += contribution(shot)
			signature = maxi(signature,shot.signature)
	subtotal = sum*SCALE if per_weapon else sum
	damage = _damage(sum)
	remaining = maxi(0,hp-damage)
