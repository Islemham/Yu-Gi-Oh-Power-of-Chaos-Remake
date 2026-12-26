extends Node2D
## MOD: cuadro Si/No de la repeticion del sorteo de premios (Yugi y Kaiba) con el aspecto del
## cuadro de dialogo del duelo (p. ej. "Activar trampa?"). Reutiliza las mismas piezas del
## juego que duel_dialog_window.gd (Yugi: yoko_u/yoko_d/tate/back; Kaiba: win_top/win_mid/
## win_bot_yes) y sus botones yes/no, con la misma apertura y pulsacion. El texto usa un tipo
## serif en negrita con relleno dorado y contorno oscuro, parecido al de los carteles de fase
## (esos son imagenes ya dibujadas, no una fuente, asi que aqui se imita).

signal answered(yes: bool)

const RewardInput = preload("res://core/duel_input.gd")
## La pantalla de premio esta centrada en x=400 (el cuadro de dialogo del duelo se centra en el
## tablero, x=0x20d, por el panel izquierdo).
const CENTER := Vector2i(400, 300)
const WIDTH := 410
const BTN := Vector2i(111, 33)
const GOLD := Color("f7d56b")
const OUTLINE := Color("2a1704")
const SUB_COLOR := Color("fff4d6")
const TITLE := {
	"s": "SIN CARTAS NUEVAS", "e": "NO NEW CARDS", "g": "KEINE NEUEN KARTEN",
	"f": "AUCUNE NOUVELLE CARTE", "i": "NESSUNA CARTA NUOVA", "j": "\u65b0\u3057\u3044\u30ab\u30fc\u30c9\u306a\u3057",
}
const SUB := {
	"s": "\u00bfQuieres volver a sacar?", "e": "Draw again?", "g": "Noch einmal ziehen?",
	"f": "Tirer \u00e0 nouveau ?", "i": "Pescare di nuovo?", "j": "\u3082\u3046\u4e00\u5ea6\u5f15\u304d\u307e\u3059\u304b\uff1f",
}

var game := "yugi"
var _title := ""
var _sub := ""
var _height := 0
var _interior_width := 358
var _text_width := 350
var _title_size := 20
var _sub_size := 14
var _text_height := 0
var _t := 0x100          # 0x100 al abrir, baja 0x20 por tick hasta 0; negativo al cerrar
var _clock := 0.0
var _blend := NativeBlend.new()
var _items: Array[Dictionary] = []
var _hover := -1
var _pressed := -1
var _feedback := 0
var _feedback_item := -1
var _keys := 0
var _font := SystemFont.new()


func setup(game_id: String, lang: String) -> void:
	game = game_id
	var key := lang if TITLE.has(lang) else "e"
	_title = TITLE[key]
	_sub = SUB[key]
	z_index = 120
	_font.font_names = PackedStringArray(["Palatino Linotype", "Book Antiqua", "Georgia", "Cambria", "Times New Roman", "Noto Serif", "serif"])
	_font.font_weight = 700
	_text_width = 322 if game == "kaiba" else 350
	_title_size = 20
	while _title_size > 12 and _font.get_string_size(_title, HORIZONTAL_ALIGNMENT_LEFT, -1, _title_size).x > _text_width:
		_title_size -= 1
	_text_height = _title_size + 8 + 18
	if game == "kaiba":
		_height = _text_height + 12 + 16
		_height += _height & 1   # 467ad0: alto par
		_interior_width = 330
	else:
		_height = (16 + 13 + _text_height + 40 + 12) / 13 * 13   # 465840: multiplo de 13
		var up := _tex("yoko_u")
		var side := _tex("tate")
		if up and side:
			_interior_width = up.get_width() - 2 * (14 + side.get_width())
	_build_items()


## Faltan las piezas de la ventana del juego: quien llama concede el premio sin preguntar.
func available() -> bool:
	if _items.size() < 2:
		return false
	if game == "kaiba":
		return _tex("win_top") != null and _tex("win_mid") != null
	return _tex("yoko_u") != null and _tex("yoko_d") != null and _tex("tate") != null and _tex("back") != null


func _top() -> int:
	return CENTER.y - _height / 2


func _bottom() -> int:
	return CENTER.y + _height / 2


func _tex(name: String) -> Texture2D:
	return Assets.texture("%s/duel/dialog/%s.png" % [game, name])


func _button_tex(base: String, state: String) -> Texture2D:
	if game == "kaiba":
		if state == "n": return _tex("null")
		var kl: String = Assets.lang if Assets.exists("kaiba/duel/dialog/%s_%s01.png" % [base, Assets.lang]) else "e"
		return _tex("%s_%s%02d" % [base, kl, 2 if state == "d" else 1])
	var lang: String = Assets.lang if Assets.exists("%s/duel/dialog/%s_%s_%s.png" % [game, base, Assets.lang, state]) else "e"
	return _tex("%s_%s_%s" % [base, lang, state])


func _build_items() -> void:
	var mask := _tex("ok_e01" if game == "kaiba" else "mask")
	var mask_img: Image = mask.get_image() if mask != null else null
	_add_button(-60, "yes", 1, mask_img)
	_add_button(60, "no", 0, mask_img)
	_hover = 0   # como el original: el puntero empieza en el primer boton


func _add_button(dx: int, base: String, answer: int, mask_img: Image) -> void:
	var cy := _bottom() - 19
	var dimensions := Vector2(BTN)
	if game == "kaiba":
		var index: int = {"yes": 4, "no": 8}[base]
		var layout := Assets.layout("kaiba/duel/dialog/button.txt")
		dx = int(str(layout.items[index].get("value", 0)))
		cy = _bottom() + int(str(layout.items[index + 1].get("value", 0)))
		var tex := _button_tex(base, "b")
		if tex:
			dimensions = tex.get_size()
			mask_img = tex.get_image()
	_items.append({"rect": Rect2(Vector2(CENTER.x + dx, cy) - dimensions / 2, dimensions), "answer": answer,
			"tex": [_button_tex(base, "n"), _button_tex(base, "b"), _button_tex(base, "d")], "mask": mask_img})


func _pick(pos: Vector2) -> int:
	if _t != 0:
		return -1
	for i in _items.size():
		var r: Rect2 = _items[i]["rect"]
		if not r.has_point(pos):
			continue
		var img: Image = _items[i]["mask"]
		var local := Vector2i(pos - r.position)
		if img != null and local.x < img.get_width() and local.y < img.get_height() and img.get_pixel(local.x, local.y).a <= 0.0:
			continue
		return i
	return -1


func _activate(index: int) -> void:
	_feedback_item = index
	_feedback = 256


func _request_answer(yes: bool) -> void:
	if _t < 0:
		return
	_t = -1
	_pressed = -1
	_hover = -1
	if game == "kaiba":
		Audio.play_sfx("kaiba/voice/internal/decide.wav")
	answered.emit(yes)


func _input(event: InputEvent) -> void:
	if _t < 0:
		return
	if event is InputEventKey and event.pressed and not event.echo:
		_keys |= RewardInput.slots(event, game)
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseMotion:
		_hover = _pick(event.position)
	elif event is InputEventMouseButton:
		_hover = _pick(event.position)
		if _feedback == 0 and _t == 0:
			if event.button_index == MOUSE_BUTTON_LEFT:
				if event.pressed:
					_pressed = _hover
				else:
					var was := _pressed
					_pressed = -1
					if was >= 0 and was == _hover:
						_activate(was)
			elif event.button_index == MOUSE_BUTTON_RIGHT and event.pressed:
				_request_answer(false)
		get_viewport().set_input_as_handled()


func _keyboard_tick() -> void:
	if _t != 0 or _feedback > 0:
		_keys = 0
		return
	if _keys & (1 << 3):
		_hover = 0
	elif _keys & (1 << 4):
		_hover = 1
	if _keys & (1 << 6) and _hover >= 0:
		_activate(_hover)
	if _keys & (1 << RewardInput.cancel_slot(game)):
		_request_answer(false)
	_keys = 0


func _process(delta: float) -> void:
	_clock += NativeClock.ticks(delta)
	while _clock >= 1.0:
		_clock -= 1.0
		_blend.tick()
		if _feedback > 0:
			_feedback -= 64   # 4302e0 en Yugi y Kaiba: 64 por tick
			if _feedback <= 0:
				_feedback = 0
				_request_answer(int(_items[_feedback_item]["answer"]) == 1)
		if _t != 0:
			_t -= 0x20
			if _t < -255:
				queue_free()
				return
		_keyboard_tick()
	_blend.fraction = _clock
	queue_redraw()


## 465c50: primero crece el ancho de las tapas; luego el alto interior.
func _frame_geometry() -> Vector2:
	var q := -absi(_t)
	if q + 256 > 127:
		return Vector2(1, DuelVisualMath.trunc_div((q + 128) * _height * 2, 256))
	return Vector2(float(q + 256) / 128.0, 0)


func _draw() -> void:
	if game == "kaiba":
		_draw_kaiba()
		return
	var geometry: Vector2 = _blend.at("frame", _frame_geometry())
	var height := int(geometry.y)
	var zoom := Vector2(geometry.x, 1)
	draw_set_transform(Vector2(CENTER) * (Vector2.ONE - zoom), 0, zoom)
	var cx := CENTER.x
	var top: int = CENTER.y - height / 2
	var back := _tex("back")
	if back != null:
		var x := cx - _interior_width / 2
		var y := top + 13
		var left := height - 13
		while left > 0:
			var seg := mini(left, int(back.get_size().y))
			draw_texture_rect_region(back, Rect2(x, y, _interior_width, seg), Rect2(0, 0, _interior_width, seg))
			y += seg
			left -= seg
	var tate := _tex("tate")
	if tate != null:
		var y := top + 13
		while y < top + height:
			var seg := mini(13, top + height - y)
			for x in [cx - WIDTH / 2 + 14, cx + WIDTH / 2 - 14 - int(tate.get_size().x)]:
				draw_texture_rect_region(tate, Rect2(x, y, tate.get_size().x, seg), Rect2(0, 0, tate.get_size().x, seg))
			y += 13
	var up := _tex("yoko_u")
	if up != null:
		var cut := maxi(13 - height, 0)
		draw_texture_rect_region(up, Rect2(cx - WIDTH / 2, top + 13 - up.get_height(), up.get_width(), up.get_height() - cut), Rect2(0, 0, up.get_width(), up.get_height() - cut))
	var down := _tex("yoko_d")
	if down != null:
		draw_texture(down, Vector2(cx - WIDTH / 2, top + height))
	draw_set_transform(Vector2.ZERO, 0, Vector2.ONE)
	if _t != 0 or geometry != _frame_geometry():
		return
	_draw_text(Vector2(cx - _text_width / 2.0, top + 13 + 3))
	for i in _items.size():
		_draw_item(i)


func _draw_kaiba() -> void:
	var q := -absi(_t)
	var small := (DuelVisualMath.cos_fx(q + 128) >> 8) * 2 if q + 256 < 129 else 512 - (DuelVisualMath.cos_fx(q) >> 8)
	var large := 8 if q + 256 < 129 else DuelVisualMath.cos_fx(q) >> 8
	var zoom: Vector2 = _blend.at("kaiba", (Vector2(large, small) if _t > 0 else Vector2(small, large)) / 256.0)
	if _t != 0 or zoom != Vector2.ONE:
		draw_set_transform(Vector2(CENTER) * (Vector2.ONE - zoom), 0, zoom)
	var top := _top()
	var up := _tex("win_top")
	var mid := _tex("win_mid")
	var lang: String = Assets.lang if Assets.exists("kaiba/duel/dialog/win_bot_yes_%s.png" % Assets.lang) else "e"
	var down := _tex("win_bot_yes_%s" % lang)
	if up: draw_texture(up, Vector2(CENTER.x - up.get_width() / 2, top - up.get_height() + 8))
	if mid:
		var height := _height + 8
		draw_texture_rect_region(mid, Rect2(CENTER.x - mid.get_width() / 2, top - 8, mid.get_width(), height), Rect2(0, mid.get_height() - height, mid.get_width(), height))
	draw_rect(Rect2(CENTER.x - 169, top, 338, _height), Color(0, 0, 0, 1.0 - 6.0 / 15.0))
	if down: draw_texture(down, Vector2(CENTER.x - down.get_width() / 2, _bottom() - 25))
	if _t != 0 or zoom != Vector2.ONE:
		return
	_draw_text(Vector2(CENTER.x - _text_width / 2.0, top + 6))
	for i in _items.size():
		_draw_item(i)


## Titulo dorado con contorno y sombra; subtitulo crema con sombra, ambos centrados.
func _draw_text(at: Vector2) -> void:
	var title_at := at + Vector2(0, _font.get_ascent(_title_size))
	draw_string(_font, title_at + Vector2(1, 3), _title, HORIZONTAL_ALIGNMENT_CENTER, _text_width, _title_size, Color(0, 0, 0, 0.75))
	draw_string_outline(_font, title_at, _title, HORIZONTAL_ALIGNMENT_CENTER, _text_width, _title_size, 5, OUTLINE)
	draw_string(_font, title_at, _title, HORIZONTAL_ALIGNMENT_CENTER, _text_width, _title_size, GOLD)
	var sub_at := at + Vector2(0, _title_size + 8 + _font.get_ascent(_sub_size))
	draw_string(_font, sub_at + Vector2(1, 1), _sub, HORIZONTAL_ALIGNMENT_CENTER, _text_width, _sub_size, Color(0, 0, 0, 0.8))
	draw_string(_font, sub_at, _sub, HORIZONTAL_ALIGNMENT_CENTER, _text_width, _sub_size, SUB_COLOR)


func _draw_item(i: int) -> void:
	var r: Rect2 = _items[i]["rect"]
	var state := 0
	if _hover == i:
		state = 2 if _pressed == i else 1
	if _feedback > 0 and _feedback_item == i:
		state = 2
	var tex: Texture2D = _items[i]["tex"][state]
	if tex != null:
		draw_texture(tex, r.position)
