class_name DuelResult
extends Node2D
## Escena de resultado tras el duelo (indice 4, 0x4633f0; maquina de estados 0x435410). Se
## dibuja sobre el campo congelado y oscurecido por el sombreado (0x464490). Detalle en
## docs/duel/POST_DUELO.md.
## - Estado 1 (0x433e50): victorias/derrotas/empates y racha del juego en el guardado.
## - Estado 6, solo si gana: cartel de resultado que se encoge (0x463160/0x463210) y YOU GET
##   (0x434cc0 elige la carta, 0x433cb0/0x433260/0x433520 la animacion); al acabar, clic o
##   decidir.
## - Estado 5, solo en match: el cartel se encoge a la vez que sale el tablero (0x434810,
##   match_board.gd); se sigue cuando no queda nada activo (0x432c00).
## - Estado 6: YOU GET solo con el resultado global DAT_005af764 == 1 (en match, 3 cartas).
## - Estado 7: fundido (0x532390) y cambio de escena.

signal finished

const CARD_W := 200
const CARD_H := 290
const RewardInput = preload("res://core/duel_input.gd")

var game := "yugi"
var result := 0
var _state := 0
var _banner := 0
var _t := 0
var _cards: Array = []  # [{id, new}]
var _sparks: Array = []
var _fade := 0
var _clock := 0.0
## Contadores de cartel, rotulo, cartas, chispas y fundido mezclados entre ticks.
var _blend := NativeBlend.new()
var _clicked := false
var _lang := "s"
var _names: Array[Label] = []
var _match := false
var _outcome := 0
var _owns_banner := true
var _board: Node2D = null
var _replay_question: PocDialog
static var _mask_shaders := {}
var _kaiba_reward_wait := 0
var _joey_reward_ready := false
var _joey_retry := false
var _joey_wait := 0
var _joey_counter := 0
var _pending_record_flags := -1
var _save_warning: PocDialog
var _joey_keys := 0
var _joey_pressed := false
var _joey_released := false
var _joey_left_down := false
var _joey_previous_down := false
var _joey_pointer := Vector2.ZERO
## Joey a54e5c & 0x40 (comando 0x28, 408410): rendición; 446df0 no cuenta el resultado.
var _surrendered := false


## `winner`: 1 gana el jugador, 2 la CPU, 3 empate (0x53d650).
func setup(game_id: String, winner: int, duel_flags: int = 0, surrendered := false) -> void:
	game = game_id
	result = winner
	_surrendered = surrendered
	z_index = 70
	_lang = Assets.lang if Assets.exists("%s/duel/get/you_get_%s1.png" % [game, Assets.lang]) else "e"
	_pending_record_flags = duel_flags
	_state = 2
	_match = Game.duel_mode == 1
	_owns_banner = winner == 1 or _match
	_outcome = Game.match_outcome if Game.duel_mode in [0, 1, 3] else winner
	if _offers_cards():
		if game == "yugi":
			_cards = _choose_cards(3 if _match else 1)   # 0x434ba0 en match
			_redraw_roll()
	else:
		_save_progress()
	# 435410 estado1, DAT_a114b4 bit8. Joey 447000 estado1: tras rendirse (a54e5c & 0x40)
	# tampoco pregunta por la repetición.
	if (duel_flags & 0x100) != 0 or (_surrendered and game == "joey"): _after_replay()


## 0x433e50: estadisticas comunes y racha (DAT_00a11218, DAT_00a11215/16).
func _record(duel_flags := 0) -> void:
	# Joey 446df0 sale en LAN (44b980): solo la CPU afecta la racha y el nivel.
	if game == "joey" and Game.duel_mode == 3:
		return
	# 446df0 con a54e5c & 0x40 (Joey) y 433e50 con DAT_a114b4 bit8 (Yugi/Kaiba, comando0x40):
	# la rendicion no suma victorias/derrotas, racha ni nivel; una victoria previa deja la racha a 0.
	if (_surrendered and game == "joey") or (game != "joey" and (duel_flags & 0x100) != 0):
		SaveData.ensure_game(game)
		if game == "joey":
			SaveData.init_joey_progress()
		var surrendered_stats: Dictionary = SaveData.data["stats"][game]
		if int(surrendered_stats.get("streak_last", 0)) == 1:
			surrendered_stats["streak"] = 0
			if game in ["yugi", "kaiba"]:
				var other := "kaiba" if game == "yugi" else "yugi"
				SaveData.data["stats"][other]["streak"] = 0
				SaveData.data["stats"][other]["streak_last"] = 1
		return
	var stats: Dictionary = SaveData.record_result(game, result)
	var last_win := int(stats.get("streak_last", 0)) == 1
	if last_win == (result == 1):
		stats["streak"] = mini(0xff, int(stats.get("streak", 0)) + 1)
	else:
		stats["streak"] = 1
	stats["streak_last"] = 1 if result == 1 else 2
	if game == "joey":
		var adjusted := RivalDeckChoice.joey_after_result(int(stats.get("level", 1)),
			Game.joey_full_cards(), int(stats["streak_last"]), int(stats["streak"]), Game.match_outcome != 0)
		stats["level"] = adjusted.x
		stats["streak"] = adjusted.y
	SaveData.data["stats"][game] = stats
	if game in ["yugi", "kaiba"]:
		var other := "kaiba" if game == "yugi" else "yugi"
		SaveData.data["stats"][other]["streak"] = stats["streak"]
		SaveData.data["stats"][other]["streak_last"] = stats["streak_last"]


## 0x434cc0: n cartas al azar entre las que se ganan en este juego (CARD_Pack.bin, orden de
## indice); 1-3 tiradas segun el % de coleccion (>= 80 %, >= 90 %) hasta que salga una nueva.
func _choose_cards(n: int) -> Array:
	_complete = false
	var pool := CardDB.obtainable_in(game)
	if LauncherSettings.egyptian_gods:   # MOD: los dioses no salen en el sorteo normal
		var regular: Array[Dictionary] = []
		for card in pool:
			if not CardDB.GODS.has(int(card["internal_id"])):
				regular.append(card)
		pool = regular
	pool.sort_custom(func(a, b): return int(a["index"]) < int(b["index"]))
	var owned := 0
	for card in pool:
		if SaveData.card_count(int(card["internal_id"])) > 0:
			owned += 1
	var pct := owned * 100 / maxi(1, pool.size())
	var tries := 1 + int(pct > 79) + int(pct > 89)
	# MOD: solo se ofrecen cartas que aun caben en un mazo (copias < limite por mazo). El % de
	# coleccion y el orden de indice siguen calculandose sobre el pool original. Si no queda
	# ninguna elegible se usa el pool completo (y se concede) para no dejar el premio vacio.
	if LauncherSettings.reward_deck_limit:
		var eligible: Array[Dictionary] = []
		for card in pool:
			if not _reward_maxed(int(card["internal_id"])):
				eligible.append(card)
		if not eligible.is_empty():
			pool = eligible
			n = mini(n, pool.size())   # evita el bucle infinito si hay menos elegibles que premios
		elif LauncherSettings.reward_complete_message:
			_complete = true   # coleccion completa: mensaje del personaje y, la primera vez, el dios
			return _god_reward()
	var pick: Array = []
	for attempt in tries:
		pick = []
		var any_new := false
		while pick.size() < n:
			var id := int(pool[UiRandom.draw_mod(pool.size())]["internal_id"])   # 0x434d5d
			if pick.any(func(c): return c["id"] == id):
				continue
			var fresh := SaveData.card_count(id) == 0
			any_new = any_new or fresh
			pick.append({"id": id, "new": fresh})
		if any_new:
			break
	return pick


## MOD: true si ya tienes tantas copias como caben en un mazo (mismo limite que el editor:
## prohibida/limitada = 1, algunas = 2, resto = 3). Las variantes del mismo nombre suman.
## Las prohibidas (limite 0) se tratan como 1 para poder seguir completando la coleccion.
func _reward_maxed(id: int) -> bool:
	var limit := maxi(1, NativeCardLimits.copy_limit(game, id, SaveData.data.get("native_system", {})))
	var have := SaveData.card_count(id)
	for variants in NativeCardLimits.COPY_VARIANTS:
		if id in variants:
			for other in variants:
				if other != id:
					have += SaveData.card_count(other)
			break
	return have >= limit


## MOD: repeticion del sorteo de premios de Joey (Jo4453d0/446a59) para Yugi y Kaiba.
## Cada premio suma al contador de la partida (guardado por juego en "reward_pity"); al llegar
## a 20 sin ninguna carta nueva el contador vuelve a 0 y se ofrece sacar otra vez. El cuadro
## reutiliza la ventana y los botones de la pregunta de repeticion de cada juego.
const RedrawDialog = preload("res://scenes/duel/reward_redraw_dialog.gd")
var _redraw_offer := false
var _redraw_counter := 0
var _redraw_rerolling := false
var _redraw_dialog: Node2D


func _redraw_enabled() -> bool:
	return LauncherSettings.reward_redraw and game in ["yugi", "kaiba"]


func _redraw_roll() -> void:
	_redraw_offer = false
	_pity_show = false
	if _complete or not _redraw_enabled() or _cards.is_empty():
		return
	var counter := int(SaveData.data.get("reward_pity", {}).get(game, 0))
	_pity_before = counter
	var r := UiRandom.draw()
	counter += (r & 7) + 3 if _match else r % 10 + 1
	_pity_total = mini(counter, PITY_GOAL)
	if counter >= 20:
		if _cards.any(func(c): return c["new"]):
			counter = 17
		else:
			counter = 0
			_redraw_offer = true
	_redraw_counter = counter
	_pity_after = counter
	_pity_show = LauncherSettings.redraw_bar
	_pity_reset_fx()


func _redraw_store_counter() -> void:
	if not _redraw_enabled():
		return
	var pity: Dictionary = SaveData.data.get_or_add("reward_pity", {})
	pity[game] = _redraw_counter


func _redraw_accept() -> void:
	_redraw_offer = false
	_redraw_store_counter()
	_save_cards()   # entra en el estado 7 cuando se guarda bien


func _redraw_again() -> void:
	_redraw_offer = false
	_redraw_counter = 0
	_pity_before = 0
	_pity_total = 0
	_pity_after = 0
	_pity_reset_fx()
	_redraw_rerolling = game == "kaiba"   # Kaiba vuelve a sortear solo al ver _t == 0
	if game == "yugi":
		_cards = _choose_cards(3 if _match else 1)
	for label in _names:
		label.free()
	_names.clear()
	_sparks.clear()
	_t = 0


## Cuadro Si/No con el aspecto del cuadro de dialogo del duelo (reward_redraw_dialog.gd). Si el
## juego no trae sus piezas, no se ofrece la repeticion y se concede el premio.
func _ask_redraw() -> void:
	var d := RedrawDialog.new()
	d.setup(game, _lang)
	if not d.available():
		d.free()
		_redraw_offer = false
		_redraw_counter = 0
		return
	d.answered.connect(func(yes: bool) -> void:
		_redraw_dialog = null
		if yes:
			_redraw_again()
		else:
			_redraw_accept())
	_redraw_dialog = d
	add_child(d)


## MOD: medidor de la repeticion, sin numeros. Muestra la carga (0..20) del contador de premios:
## sube con cada sorteo y, al llegar a 20 sin ninguna carta nueva, se ofrece repetir. Con una
## carta nueva la carga se queda en 17 (el medidor llega al final y baja un poco). Misma regla
## en Yugi, Kaiba y Joey. La ventana es la del cuadro de dialogo del duelo de cada juego, con
## sus propias piezas, y la barra va dentro de ella.
const PITY_GOAL := 20
const PITY_PALETTES := {   # [relleno claro, relleno oscuro, brillo]
	"yugi": [Color("f7d56b"), Color("c98f1f"), Color("fff2b8")],
	"kaiba": [Color("8fd6ff"), Color("2f7fc4"), Color("e2f6ff")],
	"joey": [Color("ffb070"), Color("d8561f"), Color("ffe3c8")],
}
## La ventana de Kaiba y la de Joey son grandes: se reducen para que quepan sobre el cartel del
## premio sin taparlo (el cartel empieza hacia y=137 en Yugi/Kaiba y y=93 en Joey).
const PITY_ZOOM := {"yugi": 1.0, "kaiba": 1.0, "joey": 0.68}
const PITY_SHIFT := {"yugi": 0.0, "kaiba": 0.0, "joey": -1.4}
## Panel oscuro detras de icono y barra (opacidad): el fondo de Joey es muy ruidoso.
const PITY_BACKING := {"yugi": 0.0, "kaiba": 0.0, "joey": 0.72}
var _pity_before := 0
var _pity_total := 0
var _pity_after := 0
var _pity_show := false
var _pity_prev := 0.0
var _pity_time := 0.0
var _pity_flash: Array[float] = []   # destello de cada segmento recien llenado
var _pity_ghost: Array[float] = []   # parpadeo de los segmentos que se pierden
var _pity_burst := -1.0              # edad de la onda de luz (-1 = ninguna)
var _pity_was_charged := false
var _pity_dialog_seen := false
var _pity_motes: Array[Dictionary] = []
var _pity_tick_cool := 0.0
var _pity_badge_font: SystemFont


func _pity_pending() -> bool:
	return _redraw_offer or _joey_retry


## Carga que se dibuja ahora: sube con el avance de la pantalla; si la carga se pasa de 20 y el
## sorteo trajo una carta nueva, baja a 17 al final. Con una oferta de repetir se queda llena.
func _pity_display() -> float:
	var fill := clampf(float(_t - 0x180) / 640.0, 0.0, 1.0)
	fill = fill * fill * (3.0 - 2.0 * fill)
	var shown := lerpf(float(_pity_before), float(_pity_total), fill)
	if _pity_after < _pity_total and not _pity_pending():
		shown = lerpf(shown, float(_pity_after), clampf(float(_t - 0x400) / 128.0, 0.0, 1.0))
	return shown


## Rectangulo con las esquinas redondeadas (tres rectangulos y cuatro circulos).
func _fill_round(rect: Rect2, r: float, color: Color) -> void:
	draw_rect(Rect2(rect.position.x + r, rect.position.y, rect.size.x - 2.0 * r, rect.size.y), color)
	draw_rect(Rect2(rect.position.x, rect.position.y + r, r, rect.size.y - 2.0 * r), color)
	draw_rect(Rect2(rect.end.x - r, rect.position.y + r, r, rect.size.y - 2.0 * r), color)
	for corner in [Vector2(rect.position.x + r, rect.position.y + r), Vector2(rect.end.x - r, rect.position.y + r), Vector2(rect.position.x + r, rect.end.y - r), Vector2(rect.end.x - r, rect.end.y - r)]:
		draw_circle(corner, r, color)


func _dialog_tex(name: String) -> Texture2D:
	return Assets.texture("%s/duel/dialog/%s.png" % [game, name])


## Dibuja la ventana del juego (mismas piezas y medidas que duel_dialog_window.gd, abierta del
## todo) y devuelve el rectangulo interior de la barra; Rect2() si faltan piezas.
## Marco rectangular de Kaiba dibujado (su visera es ovalada): aro naranja, placa plateada con
## puntos, panel oscuro con lineas de barrido y la insignia KC. Devuelve el panel interior.
func _draw_kaiba_frame(alpha: float, frame: Rect2) -> Rect2:
	_fill_round(frame.grow(2), 9.0, Color(0, 0, 0, 0.45 * alpha))
	_fill_round(frame, 8.0, Color(0.94, 0.54, 0.14, alpha))
	_fill_round(frame.grow(-3), 6.0, Color(0.58, 0.66, 0.79, alpha))
	draw_rect(Rect2(frame.position.x + 9, frame.position.y + 3, frame.size.x - 18, 13), Color(0.80, 0.86, 0.94, alpha))
	draw_rect(Rect2(frame.position.x + 9, frame.end.y - 16, frame.size.x - 18, 13), Color(0.74, 0.81, 0.91, alpha))
	var dot_x := frame.position.x + 16.0
	while dot_x < frame.end.x - 12.0:
		if absf(dot_x - 400.0) > 26.0:
			draw_rect(Rect2(dot_x, frame.position.y + 9, 2, 2), Color(0.42, 0.52, 0.70, 0.8 * alpha))
			draw_rect(Rect2(dot_x, frame.end.y - 11, 2, 2), Color(0.42, 0.52, 0.70, 0.8 * alpha))
		dot_x += 7.0
	var inner := Rect2(frame.position.x + 12, frame.position.y + 18, frame.size.x - 24, frame.size.y - 36)
	_fill_round(inner.grow(1.5), 5.0, Color(0.36, 0.45, 0.62, alpha))
	_fill_round(inner, 4.0, Color(0.03, 0.07, 0.15, alpha))
	for line_y in range(int(inner.position.y) + 2, int(inner.end.y) - 1, 3):
		draw_rect(Rect2(inner.position.x + 3, line_y, inner.size.x - 6, 1), Color(0.3, 0.6, 0.9, 0.07 * alpha))
	var badge := Rect2(400 - 17, frame.position.y - 5, 34, 17)
	_fill_round(badge.grow(1.5), 5.0, Color(0.94, 0.54, 0.14, alpha))
	_fill_round(badge, 4.0, Color(0.05, 0.1, 0.22, alpha))
	if _pity_badge_font == null:
		_pity_badge_font = SystemFont.new()
		_pity_badge_font.font_names = PackedStringArray(["Arial", "Liberation Sans", "Noto Sans", "sans-serif"])
		_pity_badge_font.font_weight = 800
	draw_string(_pity_badge_font, Vector2(badge.position.x, badge.position.y + 13), "KC", HORIZONTAL_ALIGNMENT_CENTER, badge.size.x, 12, Color(0.82, 0.9, 1.0, alpha))
	for corner in [Vector2(frame.position.x + 7, frame.position.y + 7), Vector2(frame.end.x - 7, frame.position.y + 7), Vector2(frame.position.x + 7, frame.end.y - 7), Vector2(frame.end.x - 7, frame.end.y - 7)]:
		draw_circle(corner, 2.2, Color(0.22, 0.28, 0.4, alpha))
		draw_circle(corner + Vector2(-0.5, -0.5), 0.9, Color(1, 1, 1, 0.55 * alpha))
	return inner


func _draw_pity_window(alpha: float) -> Rect2:
	var white := Color(1, 1, 1, alpha)
	if game == "yugi":
		var up := _dialog_tex("yoko_u")
		var down := _dialog_tex("yoko_d")
		var side := _dialog_tex("tate")
		var back := _dialog_tex("back")
		if up == null or down == null or side == null or back == null:
			return Rect2()
		var top := 50
		var h := 39   # tres piezas de 13: sitio de sobra para la barra
		var half := up.get_width() / 2
		var interior := up.get_width() - 2 * (14 + side.get_width())
		var y := top + 13
		var left := h - 13
		while left > 0:
			var seg := mini(left, int(back.get_size().y))
			draw_texture_rect_region(back, Rect2(400 - interior / 2, y, interior, seg), Rect2(0, 0, interior, seg), white)
			y += seg
			left -= seg
		y = top + 13
		while y < top + h:
			var piece := mini(13, top + h - y)
			for x in [400 - half + 14, 400 + half - 14 - side.get_width()]:
				draw_texture_rect_region(side, Rect2(x, y, side.get_width(), piece), Rect2(0, 0, side.get_width(), piece), white)
			y += 13
		draw_texture_rect_region(up, Rect2(400 - half, top + 13 - up.get_height(), up.get_width(), up.get_height()), Rect2(Vector2.ZERO, up.get_size()), white)
		draw_texture(down, Vector2(400 - half, top + h), white)
		return Rect2(235, top + 22, 330, 12)
	if game == "kaiba":
		_draw_kaiba_frame(alpha, Rect2(200, 32, 400, 64))
		return Rect2(226, 56, 348, 16)
	var base := _dialog_tex("dial_base")
	var bott := _dialog_tex("dial_bott")
	if base == null or bott == null:
		return Rect2()
	var joey_top := 44
	var joey_h := 50
	var joey_tall := mini(joey_h + 36, base.get_height())
	draw_texture_rect_region(base, Rect2(400 - base.get_width() / 2, joey_top - 36, base.get_width(), joey_tall), Rect2(0, 0, base.get_width(), joey_tall), white)
	draw_texture(bott, Vector2(400 - bott.get_width() / 2, joey_top + joey_h - 22), white)
	return Rect2(235, joey_top + 18, 330, 14)   # centrada en el hueco del panel


func _pity_reset_fx() -> void:
	_pity_prev = float(_pity_before)
	_pity_flash.resize(PITY_GOAL)
	_pity_flash.fill(0.0)
	_pity_ghost.resize(PITY_GOAL)
	_pity_ghost.fill(0.0)
	_pity_burst = -1.0
	_pity_was_charged = false
	_pity_dialog_seen = false
	_pity_motes.clear()
	_pity_time = Time.get_ticks_msec() / 1000.0


## Efectos que dependen del cambio de carga: destello y tic de cada segmento que se llena,
## parpadeo de los que se pierden, y onda de luz con sonido al quedar cargado o al abrirse
## la pregunta de repetir.
func _pity_track(shown: float, charged: bool, dt: float) -> void:
	_pity_tick_cool = maxf(0.0, _pity_tick_cool - dt)
	if shown > _pity_prev + 0.0001:
		var gained := false
		for i in range(floori(_pity_prev), mini(floori(shown + 0.0001), PITY_GOAL)):
			_pity_flash[i] = 0.35
			gained = true
		if gained and _pity_tick_cool <= 0.0:
			Audio.play_sfx("%s/voice/internal/cursor.wav" % game)
			_pity_tick_cool = 0.09
	elif shown < _pity_prev - 0.0001:
		for i in range(maxi(floori(shown), 0), mini(ceili(_pity_prev), PITY_GOAL)):
			_pity_ghost[i] = 0.5
	_pity_prev = shown
	for i in PITY_GOAL:
		_pity_flash[i] = maxf(0.0, _pity_flash[i] - dt)
		_pity_ghost[i] = maxf(0.0, _pity_ghost[i] - dt)
	if charged and not _pity_was_charged:
		_pity_burst = 0.0
		Audio.play_sfx("%s/voice/internal/chain.wav" % game)
	_pity_was_charged = charged
	var asking := _redraw_dialog != null or (game == "joey" and _joey_retry and _t >= (_cards.size() + 4) * 256)
	if asking and not _pity_dialog_seen:
		_pity_burst = 0.0
	_pity_dialog_seen = asking
	if _pity_burst >= 0.0:
		_pity_burst += dt
		if _pity_burst > 0.7:
			_pity_burst = -1.0


## Icono de "repetir": dos flechas en circulo. Gira segun se carga y da vueltas al estar lista.
func _draw_pity_icon(center: Vector2, r: float, color: Color, glow: float, spin: float, alpha: float) -> void:
	draw_circle(center, r + 1.5, Color(0, 0, 0, 0.6 * alpha))
	draw_arc(center, r + 1.5, 0.0, TAU, 28, Color(color.r, color.g, color.b, (0.35 + 0.45 * glow) * alpha), 1.0, true)
	var rr := r * 0.62
	var width := maxf(1.6, r * 0.28)
	var col := Color(color.r, color.g, color.b, alpha)
	for half in 2:
		var a0 := spin + half * PI
		var a1 := a0 + 2.2
		draw_arc(center, rr, a0, a1, 12, col, width, true)
		var dir := Vector2.from_angle(a1)
		var tip := center + dir * rr + Vector2(-dir.y, dir.x) * r * 0.5
		draw_colored_polygon(PackedVector2Array([tip, center + dir * (rr + r * 0.33), center + dir * (rr - r * 0.33)]), col)


func _draw_pity_bar() -> void:
	if not _pity_show or _cards.is_empty():
		return
	var alpha := clampf(float(_t - 0x100) / 128.0, 0.0, 1.0)
	if alpha <= 0.0:
		return
	if _pity_flash.size() != PITY_GOAL:
		_pity_reset_fx()
	var pal: Array = PITY_PALETTES.get(game, PITY_PALETTES["yugi"])
	var light: Color = pal[0]
	var dark: Color = pal[1]
	var shine: Color = pal[2]
	var shown := _pity_display()
	var charged := shown >= PITY_GOAL - 0.01 and _pity_pending()
	var clock := Time.get_ticks_msec() / 1000.0
	var dt := clampf(clock - _pity_time, 0.0, 0.1)
	_pity_time = clock
	var pulse := 0.5 + 0.5 * sin(clock * 6.5)
	_pity_track(shown, charged, dt)
	var zoom: float = PITY_ZOOM.get(game, 1.0)
	draw_set_transform(Vector2(400.0 * (1.0 - zoom), float(PITY_SHIFT.get(game, 0.0))), 0.0, Vector2(zoom, zoom))
	var bar := _draw_pity_window(alpha)
	if bar.size == Vector2.ZERO:   # sin las piezas del juego: panel simple en la parte baja
		draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
		bar = Rect2(235, 568, 330, 12)
		draw_rect(bar.grow(6), Color(0, 0, 0, 0.6 * alpha))
		draw_rect(bar.grow(6), dark, false, 1.0)
	var backing: float = PITY_BACKING.get(game, 0.0)
	if backing > 0.0:
		var panel := bar.grow(3.0)
		draw_rect(panel, Color(0.02, 0.03, 0.07, backing * alpha))
		draw_rect(panel, Color(light.r, light.g, light.b, 0.35 * alpha), false, 1.0)
	# Icono a la izquierda; la barra se queda con el resto.
	var icon_r := bar.size.y * 0.62
	var warm := clampf((shown - (PITY_GOAL - 6)) / 6.0, 0.0, 1.0)
	var glow := 1.0 if charged else warm * (0.4 + 0.3 * pulse)
	var spin := -0.6 + shown / PITY_GOAL * PI + (clock * 5.0 if charged else 0.0)
	_draw_pity_icon(Vector2(bar.position.x + icon_r + 1.5, bar.position.y + bar.size.y * 0.5), icon_r, light.lerp(shine, glow), glow, spin, alpha)
	var gap := icon_r * 2.0 + 9.0
	bar.position.x += gap
	bar.size.x -= gap
	# Calor al acercarse a la meta (ultimos 6) y resplandor al estar cargada.
	if warm > 0.0:
		draw_rect(bar.grow(2), Color(light.r, light.g, light.b, (0.05 + 0.1 * pulse) * warm * alpha))
	var step := bar.size.x / PITY_GOAL
	# Destello que recorre la parte llena.
	var sweep := fposmod(clock * 0.5, 2.2) / 2.2 * (shown * step + 80.0) - 40.0 + bar.position.x
	for i in PITY_GOAL:
		var seg := Rect2(bar.position.x + i * step, bar.position.y, step - 2.0, bar.size.y)
		draw_rect(seg, Color(0.35, 0.05, 0.05, 0.6 * alpha) if i == PITY_GOAL - 1 else Color(0, 0, 0, 0.55 * alpha))
		draw_rect(seg, Color(light.r, light.g, light.b, 0.32 * alpha), false, 1.0)
		var ghost := _pity_ghost[i]
		if ghost > 0.0 and fposmod(clock * 18.0, 1.0) < 0.5:
			draw_rect(seg, Color(light.r, light.g, light.b, 0.55 * ghost / 0.5 * alpha))
		var amount := clampf(shown - i, 0.0, 1.0)
		if amount > 0.0:
			var fill := light.lerp(dark, float(i) / PITY_GOAL)
			fill.a = alpha
			var part := Rect2(seg.position, Vector2(seg.size.x * amount, seg.size.y))
			draw_rect(part, fill)
			draw_rect(Rect2(part.position, Vector2(part.size.x, 3)), Color(shine.r, shine.g, shine.b, 0.45 * alpha))
			var near := clampf(1.0 - absf(part.position.x + part.size.x * 0.5 - sweep) / 26.0, 0.0, 1.0)
			if near > 0.0:
				draw_rect(part, Color(1, 1, 1, 0.5 * near * alpha))
		var pop := _pity_flash[i] / 0.35
		if pop > 0.0:
			draw_rect(seg.grow(1.5 * pop), Color(shine.r, shine.g, shine.b, 0.5 * pop * alpha))
			draw_rect(seg, Color(1, 1, 1, 0.6 * pop * alpha))
	if charged:
		draw_rect(bar.grow(3), Color(shine.r, shine.g, shine.b, (0.2 + 0.4 * pulse) * alpha), false, 2.0)
		draw_rect(bar, Color(light.r, light.g, light.b, 0.12 * pulse * alpha))
		if randf() < dt * 55.0 and _pity_motes.size() < 70:
			var life := randf_range(0.6, 1.1)
			_pity_motes.append({"x": bar.position.x + randf() * bar.size.x, "y": bar.position.y + bar.size.y * randf(),
					"vx": randf_range(-10.0, 10.0), "vy": randf_range(-26.0, -60.0), "life": life, "max": life, "size": randf_range(1.0, 2.2)})
	# Chispas que suben (polvo dorado, destellos azules o brasas segun el juego).
	var alive: Array[Dictionary] = []
	for m in _pity_motes:
		m["life"] = float(m["life"]) - dt
		if float(m["life"]) <= 0.0:
			continue
		m["x"] = float(m["x"]) + float(m["vx"]) * dt
		m["y"] = float(m["y"]) + float(m["vy"]) * dt
		var k := float(m["life"]) / float(m["max"])
		var mote := light.lerp(shine, k)
		var size := float(m["size"])
		if game == "kaiba":
			draw_rect(Rect2(float(m["x"]) - 0.5, float(m["y"]), 1.0, size * 4.0), Color(mote.r, mote.g, mote.b, k * alpha))
		else:
			draw_rect(Rect2(float(m["x"]) - size * 0.5, float(m["y"]) - size * 0.5, size, size), Color(mote.r, mote.g, mote.b, k * alpha))
		alive.append(m)
	_pity_motes = alive
	if charged:
		for k in 3:
			var spark := Vector2(bar.position.x + fposmod(clock * 90.0 + k * 113.0, bar.size.x), bar.position.y + bar.size.y * (0.5 + 0.35 * sin(clock * 4.0 + k * 2.1)))
			var glint := 3.0 + 2.0 * sin(clock * 9.0 + k)
			draw_rect(Rect2(spark.x - glint, spark.y - 0.5, glint * 2.0, 1.0), Color(1, 1, 1, 0.9 * alpha))
			draw_rect(Rect2(spark.x - 0.5, spark.y - glint, 1.0, glint * 2.0), Color(1, 1, 1, 0.9 * alpha))
	# Onda de luz al cargarse y al abrirse la pregunta.
	if _pity_burst >= 0.0:
		var t := _pity_burst / 0.7
		draw_rect(bar.grow_individual(4.0 + 70.0 * t, 2.0 + 12.0 * t, 4.0 + 70.0 * t, 2.0 + 12.0 * t), Color(shine.r, shine.g, shine.b, (1.0 - t) * 0.8 * alpha), false, 2.0)
		draw_rect(bar.grow_individual(2.0 + 38.0 * t, 1.0 + 6.0 * t, 2.0 + 38.0 * t, 1.0 + 6.0 * t), Color(light.r, light.g, light.b, (1.0 - t) * 0.5 * alpha), false, 1.5)
		draw_rect(bar, Color(1, 1, 1, (1.0 - t) * 0.4 * alpha))
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)


## MOD: con la coleccion completa (todas las cartas del juego en su limite por mazo) no hay carta:
## se muestra un mensaje del personaje del juego en una ventana con el marco del propio juego.
var _complete := false
var _msg_font: SystemFont
const COMPLETE_NAME := {
"yugi": {
	"e": "YUGI",
	"j": "\u904a\u622f",
	},
"kaiba": {
	"e": "KAIBA",
	"j": "\u6d77\u99ac",
	},
"joey": {
	"e": "JOEY",
	"j": "\u57ce\u4e4b\u5185",
	},
}
const COMPLETE_TEXT := {
"yugi": {
	"e": "Our collection is complete. It was never really about the cards, but the heart you put into every duel.",
	"s": "Nuestra colecci\u00f3n est\u00e1 completa. Nunca se trat\u00f3 solo de las cartas, sino del coraz\u00f3n que pones en cada duelo.",
	"g": "Unsere Sammlung ist vollst\u00e4ndig. Es ging nie nur um die Karten, sondern um das Herz, das du in jedes Duell legst.",
	"f": "Notre collection est compl\u00e8te. \u00c7a n'a jamais \u00e9t\u00e9 qu'une question de cartes, mais du c\u0153ur que tu mets dans chaque duel.",
	"i": "La nostra collezione \u00e8 completa. Non \u00e8 mai stata solo una questione di carte, ma del cuore che metti in ogni duello.",
	"j": "\u30b3\u30ec\u30af\u30b7\u30e7\u30f3\u306f\u5b8c\u6210\u3057\u305f\u306d\u3002\u5927\u5207\u306a\u306e\u306f\u30ab\u30fc\u30c9\u3058\u3083\u306a\u3044\u3002\u30c7\u30e5\u30a8\u30eb\u306b\u8fbc\u3081\u308b\u541b\u306e\u5fc3\u306a\u3093\u3060\u3002",
	},
"kaiba": {
	"e": "Hmph. Every card in the database, and still you stand before me. Don't mistake a full collection for skill.",
	"s": "Hmph. Todas las cartas de la base de datos, y aun as\u00ed sigues frente a m\u00ed. No confundas una colecci\u00f3n completa con habilidad.",
	"g": "Hmph. Jede Karte der Datenbank, und trotzdem stehst du vor mir. Verwechsle eine volle Sammlung nicht mit K\u00f6nnen.",
	"f": "Hmph. Toutes les cartes de la base de donn\u00e9es, et pourtant tu te tiens devant moi. Ne confonds pas une collection compl\u00e8te avec du talent.",
	"i": "Hmph. Ogni carta del database, eppure sei ancora davanti a me. Non scambiare una collezione completa per abilit\u00e0.",
	"j": "\u3075\u3093\u3002\u30c7\u30fc\u30bf\u30d9\u30fc\u30b9\u306e\u5168\u30ab\u30fc\u30c9\u3092\u96c6\u3081\u305f\u304b\u3002\u3060\u304c\u3001\u30b3\u30ec\u30af\u30b7\u30e7\u30f3\u304c\u63c3\u3063\u305f\u3060\u3051\u3067\u5b9f\u529b\u304c\u3042\u308b\u3068\u601d\u3046\u306a\u3088\u3002",
	},
"joey": {
	"e": "Hey, that's the whole set! You're a real duelist, and I'm proud ta call ya a friend!",
	"s": "\u00a1Eh, es el set completo! Eres un verdadero duelista, \u00a1y me enorgullece llamarte amigo!",
	"g": "Hey, das ist das ganze Set! Du bist ein echter Duellant, und ich bin stolz, dich meinen Freund zu nennen!",
	"f": "H\u00e9, c'est la collection compl\u00e8te ! T'es un vrai duelliste, et je suis fier de t'appeler mon pote !",
	"i": "Ehi, \u00e8 il set completo! Sei un vero duellante, e sono fiero di chiamarti amico!",
	"j": "\u304a\u3063\u3001\u5168\u90e8\u305d\u308d\u3048\u305f\u306e\u304b\uff01\u304a\u307e\u3048\u306f\u672c\u7269\u306e\u30c7\u30e5\u30a8\u30ea\u30b9\u30c8\u3060\u305c\u3001\u53cb\u9054\u3067\u3044\u3089\u308c\u3066\u8a87\u3089\u3057\u3044\u305c\uff01",
	},
}
const COMPLETE_COLORS := {   # [nombre, texto]
	"yugi": [Color("f7d56b"), Color("fff4d6")],
	"kaiba": [Color("8fd6ff"), Color("e8f4ff")],
	"joey": [Color("ffb070"), Color("fff0e0")],
}


## Ventana del juego para el mensaje: igual que la del medidor pero con el alto que pida el texto.
## Devuelve el rectangulo interior; Rect2() si faltan las piezas del juego.
## El dios del juego, solo si aun no se tiene (una copia como mucho).
func _god_reward() -> Array:
	var id: int = {"yugi": 1911, "kaiba": 1910, "joey": 1912}.get(game, 0)
	if not LauncherSettings.egyptian_gods or id == 0 or CardDB.by_id(id).is_empty() or SaveData.card_count(id) > 0:
		return []
	return [{"id": id, "new": true}]


func _draw_message_frame(alpha: float, center_y: float, content_h: float) -> Rect2:
	var white := Color(1, 1, 1, alpha)
	if game == "kaiba":
		var frame := Rect2(200, center_y - (content_h + 36.0) / 2.0, 400, content_h + 36.0)
		return _draw_kaiba_frame(alpha, frame)
	if game == "yugi":
		var up := _dialog_tex("yoko_u")
		var down := _dialog_tex("yoko_d")
		var side := _dialog_tex("tate")
		var back := _dialog_tex("back")
		if up == null or down == null or side == null or back == null:
			return Rect2()
		var h := int(ceil((content_h + 13.0) / 13.0)) * 13
		var top := int(center_y) - h / 2
		var half := up.get_width() / 2
		var interior := up.get_width() - 2 * (14 + side.get_width())
		var y := top + 13
		var left := h - 13
		while left > 0:
			var seg := mini(left, int(back.get_size().y))
			draw_texture_rect_region(back, Rect2(400 - interior / 2, y, interior, seg), Rect2(0, 0, interior, seg), white)
			y += seg
			left -= seg
		y = top + 13
		while y < top + h:
			var piece := mini(13, top + h - y)
			for x in [400 - half + 14, 400 + half - 14 - side.get_width()]:
				draw_texture_rect_region(side, Rect2(x, y, side.get_width(), piece), Rect2(0, 0, side.get_width(), piece), white)
			y += 13
		draw_texture_rect_region(up, Rect2(400 - half, top + 13 - up.get_height(), up.get_width(), up.get_height()), Rect2(Vector2.ZERO, up.get_size()), white)
		draw_texture(down, Vector2(400 - half, top + h), white)
		return Rect2(400 - interior / 2, top + 13, interior, h - 13)
	var base := _dialog_tex("dial_base")
	var bott := _dialog_tex("dial_bott")
	if base == null or bott == null:
		return Rect2()
	var joey_h := int(content_h) + 34
	var joey_top := int(center_y) - joey_h / 2
	var joey_tall := mini(joey_h + 36, base.get_height())
	draw_texture_rect_region(base, Rect2(400 - base.get_width() / 2, joey_top - 36, base.get_width(), joey_tall), Rect2(0, 0, base.get_width(), joey_tall), white)
	draw_texture(bott, Vector2(400 - bott.get_width() / 2, joey_top + joey_h - 22), white)
	return Rect2(400 - 165, joey_top + 8, 330, content_h)


func _draw_complete_message() -> void:
	var alpha := clampf(float(_t) / 200.0, 0.0, 1.0)
	if _msg_font == null:
		_msg_font = SystemFont.new()
		_msg_font.font_names = PackedStringArray(["Arial", "Liberation Sans", "Noto Sans", "sans-serif"] if game == "kaiba" else ["Palatino Linotype", "Book Antiqua", "Georgia", "Cambria", "Times New Roman", "Noto Serif", "serif"])
		_msg_font.font_weight = 700
	var names: Dictionary = COMPLETE_NAME[game]
	var texts: Dictionary = COMPLETE_TEXT[game]
	var who: String = names.get(_lang, names["e"])
	var body: String = texts.get(_lang, texts["e"])
	var colors: Array = COMPLETE_COLORS[game]
	var width := 320.0
	var name_size := 20
	var body_size := 17
	var wrap := TextServer.BREAK_MANDATORY | TextServer.BREAK_WORD_BOUND | TextServer.BREAK_GRAPHEME_BOUND
	var body_box := _msg_font.get_multiline_string_size(body, HORIZONTAL_ALIGNMENT_CENTER, width, body_size, -1, wrap)
	var content_h := name_size + 14.0 + body_box.y
	var center_y := 300.0 if _cards.is_empty() else 140.0   # con el dios, la ventana sube y la carta queda debajo
	var inner := _draw_message_frame(alpha, center_y, content_h)
	if inner.size == Vector2.ZERO:   # sin las piezas del juego: panel simple
		inner = Rect2(200, center_y - content_h / 2.0, 400, content_h)
		draw_rect(inner.grow(14), Color(0, 0, 0, 0.7 * alpha))
		draw_rect(inner.grow(14), colors[0], false, 2.0)
	var name_color: Color = colors[0]
	var body_color: Color = colors[1]
	var x := inner.position.x + (inner.size.x - width) / 2.0
	var top_y := inner.position.y + (inner.size.y - content_h) / 2.0
	var name_at := Vector2(x, top_y + _msg_font.get_ascent(name_size))
	draw_string(_msg_font, name_at + Vector2(1, 2), who, HORIZONTAL_ALIGNMENT_CENTER, width, name_size, Color(0, 0, 0, 0.8 * alpha))
	draw_string_outline(_msg_font, name_at, who, HORIZONTAL_ALIGNMENT_CENTER, width, name_size, 5, Color(0.1, 0.06, 0.02, alpha))
	draw_string(_msg_font, name_at, who, HORIZONTAL_ALIGNMENT_CENTER, width, name_size, Color(name_color.r, name_color.g, name_color.b, alpha))
	var body_at := Vector2(x, top_y + name_size + 14.0 + _msg_font.get_ascent(body_size))
	draw_multiline_string(_msg_font, body_at + Vector2(1, 1), body, HORIZONTAL_ALIGNMENT_CENTER, width, body_size, -1, Color(0, 0, 0, 0.8 * alpha), wrap)
	draw_multiline_string(_msg_font, body_at, body, HORIZONTAL_ALIGNMENT_CENTER, width, body_size, -1, Color(body_color.r, body_color.g, body_color.b, alpha), wrap)


func _save_cards() -> void:
	for c in _cards:
		if SaveData.card_count(c["id"]) < 255:
			SaveData.add_card(c["id"])
	_save_progress(true)


func _save_progress(accepting_reward := false) -> void:
	if _pending_record_flags >= 0:
		_record(_pending_record_flags)
		_pending_record_flags = -1
	if not SaveData.save():
		# Cartas, contador y resultado ya están en memoria. Reintentar solo la escritura.
		_save_warning = preload("res://scenes/save_retry_dialog.gd").new(game)
		_save_warning.closed.connect(func(_id: String) -> void:
			_save_warning = null
			_save_progress(accepting_reward), CONNECT_ONE_SHOT)
		add_child(_save_warning)
		return
	CloudSync.sync_now(false)
	if accepting_reward:
		_state = 7


func _input(event: InputEvent) -> void:
	if _save_warning != null:
		return
	if game == "joey" and event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		_joey_left_down = event.pressed
	if _state == 5 and _board != null:
		if (event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT) 				or (event is InputEventKey and event.pressed and not event.echo and event.keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_SPACE]):
			_board.click()
			get_viewport().set_input_as_handled()
		return
	if _state != 6 or _redraw_dialog != null:
		return  # el cuadro de repeticion recibe su propia entrada
	if game == "joey":
		if event is InputEventMouse:
			_joey_pointer = get_global_transform_with_canvas().affine_inverse() * event.position
		if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
			get_viewport().set_input_as_handled()
		elif event is InputEventKey and event.pressed and not event.echo:
			_joey_keys |= RewardInput.slots(event, game)
			get_viewport().set_input_as_handled()
		return
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		_clicked = true
		get_viewport().set_input_as_handled()
	elif event is InputEventKey and event.pressed and not event.echo and event.keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_SPACE]:
		_clicked = true
		get_viewport().set_input_as_handled()


func _process(delta: float) -> void:
	_clock += NativeClock.ticks(delta)
	while _clock >= 1.0:
		_clock -= 1.0
		_blend.tick()
		_step()
	_blend.fraction = _clock
	if _board != null: _board.show_between(_clock)
	_build_sprites()
	queue_redraw()


## 0x435410 estado 2: 0x456660(1, 400, 428) = deck_c/replay_quest.txt (w_replay_q con
## q_y/q_n). +0x2b4 == 0 (Si) -> estado 3 (guardar la repeticion), si no -> 5.
func _ask_replay() -> void:
	var dir := "%s/deck_c/" % game
	var bg := Assets.texture(dir + Assets.layout(dir + "replay_quest.txt").resource(0))
	if bg == null:
		_after_replay()
		return
	var center := Vector2(400, 460 if game == "joey" else 428)
	var half := bg.get_size() / 2.0
	var d := PocDialog.new(bg, center - (half.floor() if game in ["kaiba", "joey"] else half.ceil()))
	for pair in [["yes", "dlg_replayq_yes"], ["no", "dlg_replayq_no"]]:
		var l := Assets.layout(dir + pair[1] + ".txt")
		d.add_button(pair[0], Vector2(l.position(0)), Assets.texture(dir + l.resource(0)), Assets.texture(dir + l.resource(1)))
	d.cancel_id = "no"
	if game in ["kaiba", "joey"]:
		# Ka44f660/44f800 y Jo4739a0/461ab0 esperan el cierre tras confirmar.
		d.enable_native_editor()
		d.closing.connect(func(_id: String) -> void:
			var sound := "return" if game == "joey" and d.native_phase == 5 else "decide"
			Audio.play_sfx("%s/voice/internal/%s.wav" % [game, sound]))
		_replay_question = d
	d.closed.connect(func(id: String) -> void:
		_replay_question = null
		d.queue_free()
		if id == "yes":
			_save_replay()
		else:
			_after_replay())
	add_child(d)


## Carpeta de repeticiones guardadas (el original usa CommonDir; aqui, junto a la partida).
static func replays_dir(game_id: String) -> String:
	return Paths.save_dir.path_join("replays").path_join(game_id)


static func replay_files(game_id: String) -> PackedStringArray:
	var out := PackedStringArray()
	var dir := replays_dir(game_id)
	if DirAccess.dir_exists_absolute(dir):
		for f in DirAccess.get_files_at(dir):
			if f.get_extension().to_lower() == "ydr":
				out.append(f.get_basename())
	out.sort()
	return out


## Estado 3: lista de guardado 0x4587d0(4). Al cerrarla se pasa a 5; con Aceptar se escribe
## (0x4370b0 -> 0x436f60) y, si falla, el estado 4 avisa (0x459550) y vuelve a la lista.
## Si el nombre ya existe se confirma con el modo 2 del mismo cuadro (deck_c/overwrite.txt).
func _save_replay() -> void:
	var d: PocDialog = load("res://scenes/deck_editor/deck_file_dialog.gd").for_replay(game, 4, replay_files(game))
	d.closed.connect(func(id: String) -> void:
		if id == "ok":
			_write_replay(d.chosen_name)
		else:
			Audio.play_sfx("%s/voice/internal/return.wav" % game)
			_after_replay())
	if game != "kaiba": Audio.play_sfx("%s/voice/internal/decide.wav" % game)
	add_child(d)


func _write_replay(name: String, confirmed := false) -> void:
	var path := replays_dir(game).path_join(name + ".ydr")
	if FileAccess.file_exists(path) and not confirmed:
		var dir := "%s/deck_c/" % game
		var d := PocDialog.new(Assets.texture(dir + Assets.layout(dir + "overwrite.txt").resource(0)))
		for pair in [["ok", "dlg_ow_ok"], ["cancel", "dlg_ow_cancel"]]:
			var l := Assets.layout(dir + pair[1] + ".txt")
			d.add_button(pair[0], Vector2(l.position(0)), Assets.texture(dir + l.resource(0)), Assets.texture(dir + l.resource(1)))
		d.closed.connect(func(id: String) -> void:
			if id == "ok":
				_write_replay(name, true)
			else:
				_save_replay())
		add_child(d)
		return
	var duel := get_parent()
	if duel != null and duel.has_method("make_replay") and duel.make_replay().save(path):
		CloudSync.sync_now(false)
		_after_replay()
	else:
		Audio.play_sfx("%s/voice/internal/unable.wav" % game)
		_replay_save_error()

## ASM4356d7..435703: centro400,300; texto102c y clase459550 (warning/dlg_text_ok).
func _replay_save_error() -> void:
	_state = 41
	var dir := "%s/deck_c/" % game
	var layout := Assets.layout(dir + "warning.txt")
	var dialog := PocDialog.new(Assets.texture(dir + layout.resource(0)))
	var button := Assets.layout(dir + "dlg_text_ok.txt")
	dialog.add_button("ok", Vector2(button.position(0)), Assets.texture(dir + button.resource(0)), Assets.texture(dir + button.resource(1)))
	var texts: Variant = Assets.dialog_texts()
	dialog.lines = PackedStringArray([String(texts[0x102c])])
	dialog.text_rect = Rect2(54, 44, 223, 102) # 454b60: ancho df, area visible66.
	dialog.closed.connect(func(_id: String) -> void: _save_replay())
	add_child(dialog)


## Estado 5: en match, tablero y cartel; sin match pasa a 6 si gana el jugador, si no a 7.
func _after_replay() -> void:
	if _match:
		_state = 5
		_board = preload("res://scenes/duel/match_board.gd").new()
		_board.setup(game, Game.match_results, Game.match_duel, _outcome)
		add_child(_board)
		return
	_state = 6 if _offers_cards() else 7


## Joey 447000 estado 6: sin oferta de cartas en red (44b980, modo 3) ni tras rendirse
## (a54e5c & 0x40), aunque gane el jugador.
func _offers_cards() -> bool:
	return _outcome == 1 and not (game == "joey" and (Game.duel_mode == 3 or _surrendered))


func replay_result_phase() -> String:
	if _state == 6 and _t > 0: return "premio"
	return {2: "repetición", 21: "repetición", 5: "tablero"}.get(_state, "")


func _step() -> void:
	if _save_warning != null:
		return
	if game == "joey": _joey_sample_input()
	match _state:
		2:
			_state = 21
			_ask_replay()
		21:
			if _replay_question != null: _replay_question.native_tick()
		5:
			if _banner < 0x100:
				_banner += 0x10
			if _board != null:
				_board.step()
				if not _board.active and _banner >= 0x100:
					_board.queue_free()
					_board = null
					if game in ["yugi", "kaiba"] and _outcome == 0:
						# Y43588b/Ka4359d0: si el match sigue, abre el Side con el barrido 2a al terminar el tablero.
						_state = 8
						finished.emit()
					else:
						_state = 6 if _offers_cards() else 7
		6:
			if _redraw_dialog != null:
				pass   # el cuadro de repeticion lleva su propio reloj
			elif _banner < 0x100:
				# 0x463210: +0x10 por paso; el cartel se dibuja a escala 0x100 - contador.
				_banner += 0x10
			elif game == "kaiba" and _kaiba_reward_wait < 2:
				# 4359d0: termina el subestado 0 antes de seleccionar en el 1.
				_kaiba_reward_wait += 1
			else:
				if game == "joey":
					_joey_reward_step()
					return
				if _t == 0:
					if game == "kaiba":
						_cards = _choose_cards(3 if _match else 1) # 435280
						if _redraw_rerolling:
							_redraw_rerolling = false
						else:
							_redraw_roll()
					_build_names()
				_t += 8
				if game == "joey":
					# 0x445a10: el premio común retiene T en (n+4)*256 hasta decidir.
					_t = mini(_t, (_cards.size() + 4) * 0x100)
				if _t == 8:
					Audio.play_music("%s/voice/stream/%s.wav" % [game, "j_get" if game == "yugi" else "m_get"], false)
				for s in _sparks:
					s["f"] += 0x10
				_sparks = _sparks.filter(func(s): return s["f"] < 0x100)
				_spawn_sparks()
				if _redraw_offer:
					_t = mini(_t, (_cards.size() + 4) * 0x100)
				if _t >= (_cards.size() + 4) * 0x100 and _clicked:
					if _redraw_offer:
						_ask_redraw()
					else:
						if not _complete:
							_redraw_store_counter()
						_save_cards()
		7:
			for label in _names:
				label.visible = false
			# Y43588b/Ka4359d0/Jo447000: Game.goto usa el último fotograma para el barrido 2a.
			var uses_scene_wipe := game in ["yugi", "kaiba", "joey"]
			if not uses_scene_wipe:
				_fade += 0x10
			if uses_scene_wipe or _fade >= 0x100:
				_state = 8
				finished.emit()
	_clicked = false
	_joey_keys = 0

func _joey_sample_input() -> void:
	_joey_pressed = _joey_left_down and not _joey_previous_down
	_joey_released = not _joey_left_down and _joey_previous_down
	_joey_previous_down = _joey_left_down

## Jo444eb0/445640: una oferta completa; el MT extra depende del estado persistente.
func _joey_choose_reward() -> void:
	_cards = _choose_cards(3 if _match else 1)
	if _complete:   # MOD: sin repeticion; el contador de Joey se queda como estaba
		_joey_counter = SaveData.native_option_byte(0x10ed)
		_joey_retry = false
		_pity_show = false
		for label in _names: label.free()
		_names.clear()
		_sparks.clear()
		_build_names()
		_t = 0
		_joey_reward_ready = true
		return
	_joey_counter = SaveData.native_option_byte(0x10ed)
	_pity_before = _joey_counter
	if _joey_retry:
		_joey_counter = 0
		_pity_before = 0
		_pity_total = 0
		_joey_retry = false
	else:
		var r := UiRandom.draw()
		_joey_counter += (r & 7) + 3 if _match else r % 10 + 1
		_pity_total = mini(_joey_counter, PITY_GOAL)
		if _joey_counter >= 20:
			if _cards.any(func(c): return c["new"]): _joey_counter = 17
			else:
				_joey_counter = 0
				_joey_retry = true
	_pity_after = _joey_counter
	_pity_show = LauncherSettings.redraw_bar
	_pity_reset_fx()
	for label in _names: label.free()
	_names.clear()
	_sparks.clear()
	_build_names()
	_t = 0 #4453d0 reconstruye el premio; 445a4a apaga retry después de repetir.
	_joey_reward_ready = true

func _joey_dialog_factor() -> int:
	return mini(256, _joey_wait * 4) if _joey_wait > 0 else clampi((_t - (_cards.size() + 4) * 256) * 4, 0, 256)

func _joey_button_rect(index: int) -> Rect2:
	var texture := _tex("retry_%s1_%s" % ["y" if index == 0 else "n", _lang])
	var y := 600 - (600 - 450) * _joey_dialog_factor() / 256
	return Rect2(Vector2(176 + (116 if index == 0 else 234), y + 80), texture.get_size() if texture != null else Vector2.ZERO)

func _joey_focus(index: int) -> void:
	_joey_pointer = _joey_button_rect(index).get_center().floor()
	if is_inside_tree() and PointerGlide.may_warp():
		get_viewport().warp_mouse(get_global_transform_with_canvas() * _joey_pointer)

func _joey_accept() -> void:
	if _state == 6 and _save_warning == null:
		SaveData.set_native_option_byte(0x10ed, _joey_counter)
		_save_cards()

func _joey_reward_step() -> void:
	if not _joey_reward_ready:
		if _cards.is_empty(): _joey_choose_reward()
		else:
			_joey_reward_ready = true # fixtures con oferta explícita.
			_build_names()
	var limit := (_cards.size() + 4) * 256
	if _joey_wait > 0:
		_joey_wait -= 8
		if _joey_wait == 0:
			_joey_choose_reward()
			_joey_retry = false
	elif _t != limit:
		_t += 8
	if _t == 8: Audio.play_music("joey/voice/stream/m_get.wav", false)
	for s in _sparks: s["f"] += 16
	_sparks = _sparks.filter(func(s): return s["f"] < 256)
	_spawn_sparks()
	_joey_decide(limit)
	_joey_keys = 0
	_joey_pressed = false
	_joey_released = false
	_clicked = false

## Jo446a59..446dd4: soltar al límite; pulsar/Enter en los botones de repetir.
func _joey_decide(limit: int) -> void:
	if _t == limit and (_joey_released or _joey_keys & (1 << 6)):
		if not _joey_retry:
			_joey_accept()
			return
		Audio.play_sfx("joey/voice/internal/decide.wav")
		_t += 8
	if not _joey_retry or _t <= limit: return
	if _joey_wait == 0 and _t == limit + 64: _joey_focus(0)
	if _joey_dialog_factor() != 256: return
	var choice := -1
	if _joey_pressed or _joey_keys & (1 << 6):
		for index in 2:
			if _joey_button_rect(index).has_point(_joey_pointer): choice = index
	if _joey_keys & (1 << 3): _joey_focus(0)
	elif _joey_keys & (1 << 4): _joey_focus(1)
	if _joey_keys & (1 << 20): choice = 1
	if choice == 0:
		_joey_wait = 64
		Audio.fade_native(8)
	elif choice == 1: _joey_accept()


func _card_x(k: int) -> int:
	return 400 if _cards.size() == 1 else [160, 400, 640][k]


## Centros de la carta y del rótulo en duel/get/youget.txt.
func _card_y() -> int:
	return 380 if game == "joey" else 400


func _title_y() -> int:
	return 125 if game == "joey" else 175


func _title_rect(size: Vector2) -> Rect2:
	var half := size / 2.0
	if game in ["kaiba", "joey"]:
		half = half.floor()
	return Rect2(Vector2(400, _title_y()) - half, size)


func _build_names() -> void:
	# 434270 y 4453d0 fijan los nombres amarillos sobre el borde de la carta.
	var classic := game in ["kaiba", "joey"]
	# 4337f0/445a10 omiten el nombre para la instalación inglesa (selector 1).
	if classic and Assets.lang == "e":
		return
	var name_center := _card_y() - CARD_H / 2 - int({"joey": 17, "kaiba": 11}.get(game, 16))
	for k in _cards.size():
		var label := Label.new()
		label.text = CardDB.name_of(_cards[k]["id"])
		label.add_theme_font_size_override("font_size", 14 if game == "joey" else 13)
		label.add_theme_color_override("font_color", Color.YELLOW if classic else Color.WHITE)
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		if classic:
			label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		label.size = Vector2(0x10a, 18)
		label.position = Vector2(_card_x(k) - 0x10a / 2, name_center - 9)
		label.visible = false
		add_child(label)
		if classic:
			label.position.y = name_center - label.size.y / 2.0
		_names.append(label)


## 0x433b4a: con 0x280 <= tC < 0x300, una chispa cada 0x10 de T en un punto de la carta nueva.
func _spawn_sparks() -> void:
	for k in _cards.size():
		if not _cards[k]["new"]:
			continue
		var tc := _t - 0x100 * k
		if tc >= 0x280 and tc < 0x300 and (tc - 0x280) % 16 == 0:
			# 0x433b63 (x) y 0x433b8e (y), en ese orden.
			var x := _card_x(k) + UiRandom.draw_mod(CARD_W) - CARD_W / 2
			_sparks.append({"pos": Vector2(x, _card_y() + UiRandom.draw_mod(CARD_H) - CARD_H / 2), "f": 0})


func _tex(name: String) -> Texture2D:
	var path := "%s/duel/get/%s.png" % [game, name]
	return Assets.texture(path) if Assets.exists(path) else null


func _banner_visible() -> bool:
	return _owns_banner and _banner < 0x100 and _state in [2, 21, 3, 4, 5, 6]


func _draw() -> void:
	# El cartel transferido desde el duelo sigue visible durante la pregunta
	# de repeticion; despues se encoge desde esa misma imagen sin reaparecer.
	if _banner_visible():
		_draw_banner()
	if _state == 6:
		if _banner >= 0x100 and _t > 0:
			if _complete:
				_draw_complete_message()
				for k in _cards.size():
					_draw_card(k)
			else:
				_draw_title()
				for k in _cards.size():
					_draw_card(k)
			for s in _sparks:
				_draw_spark(s)
			_draw_pity_bar()
			if game == "joey" and _joey_retry and _t > (_cards.size() + 4) * 256:
				_draw_joey_retry()
	if _fade > 0:
		draw_rect(Rect2(0, 0, 800, 600), Color(0, 0, 0, minf(1.0, _blend.at("fade", _fade) / 256.0)))

func _draw_joey_retry() -> void:
	var factor := _joey_dialog_factor()
	var bg := _tex("retry_w_%s" % _lang)
	if bg != null: draw_texture(bg, Vector2(176, 600 - 150 * factor / 256))
	for index in 2:
		var rect := _joey_button_rect(index)
		var pressed := rect.has_point(_joey_pointer) and PlatformInput.mouse_pressed(MOUSE_BUTTON_LEFT)
		var texture := _tex("retry_%s%d_%s" % ["y" if index == 0 else "n", 2 if pressed else 1, _lang])
		if texture != null: draw_texture(texture, rect.position)


## 0x463210: duel_win/lose/draw centrado en (400, 300) a escala 0x100 - contador.
func _draw_banner() -> void:
	var name: String = ["duel_win_%s", "duel_lose_%s", "duel_draw_%s"][clampi(result - 1, 0, 2)]
	var path := "%s/duel/effect/%s.png" % [game, name % _lang]
	if not Assets.exists(path):
		path = "%s/duel/effect/%s.png" % [game, name % "e"]
	var tex := Assets.texture(path)
	if tex == null:
		return
	var s: float = _blend.at("banner", float(0x100 - _banner) / 256.0)
	var size := tex.get_size() * s
	draw_texture_rect(tex, Rect2(Vector2(400, 300) - size / 2, size), false)


func _masked(src: Texture2D, mask: Texture2D, size: Vector2, shift: float, repeat: bool, additive: bool) -> ShaderMaterial:
	var key := 1 if additive else 0
	if not _mask_shaders.has(key):
		var sh := Shader.new()
		sh.code = "shader_type canvas_item;
" + ("render_mode blend_add;
" if additive else "") + """
uniform sampler2D src : repeat_enable;
uniform sampler2D mask_tex;
uniform vec2 dst_size;
uniform vec2 src_size;
uniform float shift;
uniform bool wrap;
void fragment() {
	vec2 p = UV * dst_size - vec2(shift, 0.0);
	vec4 c = vec4(0.0);
	if (wrap || (p.x >= 0.0 && p.x < src_size.x && p.y >= 0.0 && p.y < src_size.y))
		c = texture(src, p / src_size);
	c.a *= texture(mask_tex, UV).b * COLOR.a;
	COLOR = c;
}"""
		_mask_shaders[key] = sh
	var mat := ShaderMaterial.new()
	mat.shader = _mask_shaders[key]
	mat.set_shader_parameter("src", src)
	mat.set_shader_parameter("mask_tex", mask)
	mat.set_shader_parameter("dst_size", size)
	mat.set_shader_parameter("src_size", src.get_size())
	mat.set_shader_parameter("shift", shift)
	mat.set_shader_parameter("wrap", repeat)
	return mat


## Capas con mascara (vtable+0x94): brillo del rotulo (aditivo, +0xa0) y arcoiris de NEW.
func _build_sprites() -> void:
	for c in get_children():
		if c is Sprite2D:
			c.free()
	if _state != 6 or _banner < 0x100 or _t <= 0 or _complete:
		return
	var stem := "you_get_%s" % _lang if _cards.size() == 1 else "you_gets_%s" % _lang
	var normal := _tex(stem + "2")
	var mask := _tex(stem + "_mask")
	var ref := _tex("you_get_ref1")
	if normal != null and mask != null and ref != null and _t >= 0x100 and _t < 0x200:
		var size := normal.get_size()
		var shift: float = _blend.at("shine", ((ref.get_width() + size.x) * (_t - 0x100) / 256) - ref.get_width())
		_sprite(normal, _title_rect(size), 1.0, _masked(ref, mask, size, shift, false, true))
	# 0x4337a8: reflejo ref2 sobre la carta, aditivo (+0xa0) y recortado a la carta.
	var ref2 := _tex("you_get_ref2")
	for k in _cards.size():
		var tb := _t - 0x100 * k
		if ref2 == null or tb <= 0x200 or tb > 0x300:
			continue
		var x: float = _blend.at(["ref2", k], ((ref2.get_width() + CARD_W) * (tb - 0x200) / 256) - ref2.get_width())
		var left := maxf(0, x)
		var src_x := maxf(0, -x)
		var w := minf(ref2.get_width() - src_x, CARD_W - left)
		if w <= 0:
			continue
		var s := Sprite2D.new()
		s.texture = ref2
		s.centered = false
		s.region_enabled = true
		s.region_rect = Rect2(src_x, 0, w, mini(CARD_H, ref2.get_height()))
		s.position = Vector2(_card_x(k) - CARD_W / 2 + left, _card_y() - CARD_H / 2)
		var add := CanvasItemMaterial.new()
		add.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
		s.material = add
		add_child(s)
	for k in _cards.size():
		var tc := _t - 0x100 * k
		if not _cards[k]["new"] or tc <= 0x300 or tc > 0x500:
			continue
		var label := _tex("card_new_%s" % _lang)
		var nmask := _tex("card_new_%s_mask" % _lang)
		var rain := _tex("card_new_rain")
		if label == null or nmask == null or rain == null:
			continue
		var u := tc & 0xff
		# El arcoiris se repite: se mezcla el desplazamiento sin envolver, para que al volver a
		# empezar no recorra todo su ancho en un tick.
		var shift2: float = _blend.at(["rain", k], -(((0x100 - u) * rain.get_width()) >> 8) + (tc >> 8) * rain.get_width())
		_sprite(label, _blend.at(["new", k], _new_rect(k, tc, label)), _blend.at(["new_alpha", k], _new_alpha(tc)) / 255.0, _masked(rain, nmask, label.get_size(), shift2, true, false))


func _sprite(tex: Texture2D, rect: Rect2, alpha: float, mat: Material) -> void:
	var s := Sprite2D.new()
	s.texture = tex
	s.centered = false
	s.position = rect.position
	s.scale = rect.size / tex.get_size()
	s.modulate.a = alpha
	s.material = mat
	if mat == null:
		preload("res://scenes/duel/keyed_edge.gd").apply_if_keyed(s, tex)
	add_child(s)


## 0x433260: rotulo YOU GET (base 0 con 1 carta, 3 con tres).
func _draw_title() -> void:
	var stem := "you_get_%s" % _lang if _cards.size() == 1 else "you_gets_%s" % _lang
	var white := _tex(stem + "1")
	var normal := _tex(stem + "2")
	if white == null or normal == null:
		return
	var rect := _title_rect(normal.get_size())
	if _t <= 0x80:
		_draw_scattered(white, rect.position, _blend.at("scatter", _t * 2))
	elif _t < 0x100:
		draw_texture_rect(normal, rect, false)
		draw_texture_rect(white, rect, false, Color(1, 1, 1, _blend.at("white", (0x100 - _t) * 2) / 256.0))
	else:
		draw_texture_rect(normal, rect, false)


## Tabla de 0x52daa0/0x52d6f0: 256 bytes de rand() de MSVC tras srand(0).
static var _scatter_table := PackedByteArray()

static func _scatter_bytes() -> PackedByteArray:
	if _scatter_table.is_empty():
		var hold := 0
		_scatter_table.resize(256)
		for i in 256:
			hold = (hold * 214013 + 2531011) & 0xffffffff
			_scatter_table[i] = ((hold >> 16) & 0x7fff) & 0xff
	return _scatter_table


## 0x52deb0 (modo 3, vtable+0x4c): la imagen en bloques de 4x2 desplazados hacia fuera del
## centro; el desplazamiento es tabla * direccion * k >> 16, con la direccion normalizada a 256
## (raiz truncada, 0x585f5c) y k = (w + h) - ((w + h) * p >> 8). Con p > 0xff, entera.
## `p` llega mezclado entre ticks: los desplazamientos se calculan en coma flotante y se
## redondean hacia abajo como el >> 16 del original, iguales en los ticks enteros.
func _draw_scattered(tex: Texture2D, origin: Vector2, p: float) -> void:
	if p <= 0:
		return
	var w := tex.get_width()
	var h := tex.get_height()
	if p > 0xff:
		draw_texture(tex, origin)
		return
	var table := _scatter_bytes()
	var k := (w + h) - floorf((w + h) * p / 256.0)
	var seed_x := 0
	var seed_y := 1
	var y := 0
	while y < h:
		var x := 0
		while x < w:
			var dx := x - w / 2
			var dy := y - h / 2
			var length := int(sqrt(float(dx * dx + dy * dy)))
			if length != 0:
				dx = int(float(dx * 0x100) / length)
				dy = int(float(dy * 0x100) / length)
			var bw := mini(4, w - x)
			var bh := mini(2, h - y)
			var ox := floorf(table[(seed_x + x) & 0xff] * dx * k / 65536.0)
			var oy := floorf(table[(seed_y + x) & 0xff] * dy * k / 65536.0)
			draw_texture_rect_region(tex, Rect2(origin + Vector2(x + ox, y + oy), Vector2(bw, bh)), Rect2(x, y, bw, bh))
			x += 4
		y += 2
		seed_y += 0x26
		seed_x += 0x1a


## 0x433520: aparicion del reverso, giro, reflejo y nombre de la carta k.
func _draw_card(k: int) -> void:
	var ta := _t - 0x40 * k
	var tb := _t - 0x100 * k
	var cx := _card_x(k)
	var back := Assets.texture("common/card/card_ura.png")
	var face := CardDB.card_texture(_cards[k]["id"])
	var rect := Rect2(cx - CARD_W / 2, _card_y() - CARD_H / 2, CARD_W, CARD_H)
	if ta <= 0x80:
		return
	if ta < 0x100:
		draw_texture_rect(back, rect, false, Color(1, 1, 1, _blend.at(["back", k], 2 * ta - 0x100) / 256.0))
		return
	if tb <= 0x180:
		draw_texture_rect(back, rect, false)
		return
	if tb <= 0x200:
		var a := 2 * tb - 0x300
		var w: float = _blend.at(["flip", k], absi((DuelVisualMath.cos_fx(a & 0x1ff) * CARD_W) >> 16))
		draw_texture_rect(back if a < 0x80 else face, Rect2(cx - w / 2, rect.position.y, w, CARD_H), false)
		return
	draw_texture_rect(face, rect, false)
	if tb <= 0x300:
		pass  # reflejo aditivo en _build_sprites
	elif k < _names.size():
		_names[k].visible = true
	if _cards[k]["new"]:
		_draw_new(k, tb)


## 0x433a86: etiqueta NEW: aparece, se queda y se amplia (el arcoiris va en _build_sprites).
func _new_alpha(tc: int) -> int:
	if tc <= 0x380 or tc >= 0x480:
		return clampi(DuelVisualMath.cos_fx(((tc & 0xff) - 0x80) & 0x1ff) >> 8, 0, 255)
	return 255


func _new_rect(k: int, tc: int, label: Texture2D) -> Rect2:
	var size := label.get_size()
	if tc > 0x480:
		# (u - 0x40) / 0x40: de 1x (u = 0x80) a casi 3x, sin salto.
		size *= float((tc & 0xff) - 0x40) / 0x40
	return Rect2(Vector2(_card_x(k), _card_y()) - size / 2, size)


func _draw_new(k: int, tc: int) -> void:
	if tc <= 0x300 or tc > 0x500:
		return
	var label := _tex("card_new_%s" % _lang)
	if label != null:
		draw_texture_rect(label, _blend.at(["new", k], _new_rect(k, tc, label)), false, Color(1, 1, 1, _blend.at(["new_alpha", k], _new_alpha(tc)) / 255.0))


## 0x432810: chispa que crece y se apaga en 16 pasos.
func _draw_spark(s: Dictionary) -> void:
	var tex := _tex("card_new_hikari")
	if tex == null:
		return
	var f: int = s["f"]
	var sz: float = _blend.at(["spark", s["pos"]], mini(0xff, 2 * (0x80 - absi(f - 0x80))))
	var size := tex.get_size() * sz / 256.0
	draw_texture_rect(tex, Rect2(s["pos"] - size / 2, size), false, Color(1, 1, 1, sz / 255.0))
