extends Node2D

## Cache the top-down plan in one retained canvas. Hover previews, panning
## and zooming need no terrain rebuild, even for an XL layout.
const Layout := preload("res://simulation/map_layout.gd")
const Field := preload("res://view/field.gd")
const R := 20.0
const GROUND := [Color("92a56a"),Color("54845b"),Color("2e614b"),Color("968571"),
	Color("be9768"),Color("d4b68b"),Color("3b7692"),Color("508ca4"),Color("649fae")]
const INK := Color("17282a")
var map: Layout
var heights := false
var focus_zone := -1

static func center(p: Vector2i) -> Vector2:
	return Vector2((p.x+p.y*0.5)*Field.SQ,p.y*1.5)*R

static func hexagon(at: Vector2,radius: float) -> PackedVector2Array:
	var pts := PackedVector2Array()
	for d in 6:
		pts.append(at+Vector2.from_angle((d-0.5)*PI/3)*radius)
	return pts

func fit(size: Vector2,left: float) -> void:
	position = Vector2((size.x+left)/2,size.y/2)
	scale = Vector2.ONE*minf((size.x-left-42)/((map.width+1)*Field.SQ*R),(size.y-218)/((map.height+1)*1.5*R))

func pick(pixel: Vector2) -> int:
	var p := to_local(pixel)/R
	return map.index(Field.nearest(Vector3(p.x,0,p.y)))

func screen(i: int) -> Vector2:
	return to_global(center(map.point(i)))

func zoom_at(pixel: Vector2,factor: float) -> void:
	var local := to_local(pixel)
	scale = Vector2.ONE*clampf(scale.x*factor,0.12,3.8)
	position += pixel-to_global(local)

static func sector_color(id: int) -> Color:
	return Color.from_hsv(fposmod(0.115+id*0.382,1.0),0.6,1.0)

func _symbol(kind: int,at: Vector2,variant: int) -> void:
	var pos := at+Vector2(-2,1).rotated(variant*PI/2)
	match kind:
		Layout.DENSE,Layout.FOREST:
			for n in (3 if kind==Layout.DENSE else 1):
				var t := pos+Vector2(5*n-3,(n%2)*5)
				draw_colored_polygon(PackedVector2Array([t+Vector2(0,-10),t+Vector2(6,5),t+Vector2(-6,5)]),Color("194535"))
				draw_line(t+Vector2(0,-6),t+Vector2(-3,1),Color("87a75d"),1.8)
		Layout.BUILDING,Layout.TOWER:
			draw_rect(Rect2(pos-Vector2(6,4),Vector2(13,10)),INK)
			draw_rect(Rect2(pos-Vector2(6,6),Vector2(10,8)),Color("f6d5aa"))
			if kind==Layout.TOWER:
				draw_rect(Rect2(pos-Vector2(2,11),Vector2(8,15)),Color("693d33"))
				draw_rect(Rect2(pos-Vector2(2,11),Vector2(8,5)),Color("ffcc92"))
		Layout.ROCK:
			draw_colored_polygon(hexagon(pos,7),Color("675d51"))
			draw_colored_polygon(hexagon(pos+Vector2(7,-3),4),Color("d7cdb5"))
		Layout.BRIDGE: draw_circle(at,10,Color("d59d57"))
		Layout.FORD:
			for n in range(-1,2):
				draw_circle(pos+Vector2(n*7,0),2.6,Color("ece7c0"))
		Layout.RIVER:
			draw_line(pos+Vector2(-6,-1),pos+Vector2(3,-1),Color("80bac6"),1.5)
		_:
			if variant>0:
				draw_circle(pos,2.4,Color("688455"))

func _draw() -> void:
	var count := map.width*map.height
	for i in count:
		var at := center(map.point(i))
		var kind := map.read(i,Layout.KIND)
		var height := map.read(i,Layout.HEIGHT)
		var tint: Color = GROUND[kind]
		tint = tint.darkened(0.18) if height==0 else tint.lightened((height-1)*0.12)
		var sector := map.read(i,Layout.ZONE)
		if sector>=0:
			tint = tint.lerp(sector_color(sector),0.45 if sector==focus_zone else 0.13)
		draw_colored_polygon(hexagon(at,R-0.45),tint)
		if heights:
			draw_string(ThemeDB.fallback_font,at+Vector2(-5,5),str(height),HORIZONTAL_ALIGNMENT_LEFT,-1,15,INK)
		else:
			_symbol(kind,at,map.read(i,Layout.STYLE))
	for i in count:
		var p := map.point(i)
		var at := center(p)
		var sector := map.read(i,Layout.ZONE)
		var team := map.read(i,Layout.DEPLOY)
		var roads := map.read(i,Layout.ROAD)
		var cliffs := map.read(i,Layout.CLIFF)
		if sector>=0 or cliffs or roads:
			var pts := hexagon(at,R)
			for d in 6:
				var n := map.index(p+Layout.DIR[d])
				var a := pts[d]
				var b := pts[(d+1)%6]
				if sector>=0 and (n<0 or map.read(n,Layout.ZONE)!=sector):
					draw_line(a,b,INK,4)
					draw_line(a,b,sector_color(sector),2.5)
				if d>=3:
					continue
				if roads&(1<<d):
					var to := center(p+Layout.DIR[d])
					draw_line(at,to,Color("654c31"),5)
					draw_line(at,to,Color("ffe7b2"),2.8)
				if cliffs&(1<<d):
					draw_line(a,b,INK,6)
					draw_dashed_line(a,b,Color("ff9965"),3,4)
		if team>=0:
			var badge := hexagon(at,R*0.71)
			badge.append(badge[0])
			draw_polyline(badge,Field.TEAMS[team],3.5)
		if i in map.spawns:
			draw_circle(at,12,INK)
			draw_circle(at,10,Field.TEAMS[map.spawns.find(i)],false,2.5)
			draw_string(ThemeDB.fallback_font,at+Vector2(-4,5),"S",HORIZONTAL_ALIGNMENT_LEFT,-1,14,Color.WHITE)
