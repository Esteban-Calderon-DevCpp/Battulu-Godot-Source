extends CharacterBody2D

# =====================================================================
# RYUGAN - Personaje controlado por el jugador
#
# Teclas:
#   Izquierda / Derecha   Caminar
#   A                     Combo A, AA, AAA, AAAA
#   A, A, A, D            Rematador AAAD
#   D, D                  Combo D, DD
#   W                     Proyectil
#   W + Arriba / Abajo    Variantes del proyectil
#   Z                     Especial de 6 tramos (solo el ultimo hace dano)
# =====================================================================

signal player_died
signal z_attack_started  # Ladron apaga su IA
signal z_attack_ended    # Ladron la reactiva

# --- Nodos ---
@onready var anim_sprite: AnimatedSprite2D = $AnimatedSprite2D
@onready var anim_player: AnimationPlayer = $AnimationPlayer
@onready var hurtbox: Node2D = $Hurtbox
@onready var punch_sound = $PunchSound
@onready var fireball_sound = $FireBallSound
@onready var wa_fire_sound = $WAFireSound
@onready var wab_fire_sound = $WABFireSound

# --- Constantes ---
const BASE_SPEED: float = 3.4
const MIN_DISTANCE_TO_ENEMY: float = 80.0
const LIMIT_LEFT: float = 100.0
const LIMIT_RIGHT: float = 1100.0
const A_COMBO_WINDOW: float = 0.6
const D_COMBO_WINDOW: float = 0.6
const Z_REENTRY_COOLDOWN_TIME: float = 0.2
const Z_DAMAGE: int = 50
const Z_PARTS: Array = [
	"Tecla_Z _I", "Tecla_Z_II", "Tecla_Z_III",
	"Tecla_Z_IV", "Tecla_Z_V", "Tecla_Z_VI",
]
const A_COMBO: Array = ["Tecla_A", "AA", "AAA", "AAAA"]

# Dano de cada ataque. El Z se calcula aparte.
const ATTACK_DAMAGE: Dictionary = {
	"Tecla_A": 10, "AA": 12, "AAA": 15, "AAAA": 25, "AAAD": 30,
	"Tecla_D": 20, "DD": 24,
	"Tecla_W": 25, "Tecla_WA": 25, "Tecla_WABajo": 30,
}
const DEFAULT_DAMAGE: int = 17

# Velocidad propia de algunos ataques. Los demas usan BASE_SPEED.
const ATTACK_SPEED: Dictionary = {
	"Tecla_A": 8.5, "Tecla_D": 6.5, "DD": 6.5, "Tecla_W": 6.5,
}

# --- Ajustes visibles en el Inspector ---
@export_group("Ajustable - Velocidad y combos")
## Multiplica la velocidad de caminar y atacar.
@export_range(0.5, 2.5, 0.05) var speed_multiplier: float = 1.3
## Tiempo que se guarda una tecla (A, D, Z) pulsada mientras Ryugan esta ocupado.
@export_range(0.0, 1.0, 0.05) var input_buffer_time: float = 0.35

@export_group("Ajustable - Golpe final del Z")
## Alcance horizontal del golpe final.
@export var z_fallback_range: float = 600.0
## Segundos entre el inicio del tramo 6 y el impacto.
@export_range(0.0, 1.0, 0.01) var z_fallback_hit_delay: float = 0.12

@export_group("Ajustable - Dano por codigo (D y DD)")
## Aplica el dano de D y DD aunque el Hitbox no funcione.
@export var code_damage_enabled: bool = true
## Alcance horizontal de D y DD.
@export var code_damage_range: float = 200.0
## Segundos entre el inicio del golpe y el impacto.
@export_range(0.0, 1.0, 0.01) var d_hit_delay: float = 0.2

# --- Estado de combate ---
var health: int = 150
var max_health: int = 150
var invulnerable: bool = false
var invulnerability_time: float = 0.28
var is_hit: bool = false
var is_hitstun: bool = false
var barra_vida = null
var enemy: CharacterBody2D = null
var attack_serial: int = 0  # Permite cancelar impactos pendientes

# --- Estado de movimiento y animacion ---
var is_walking: bool = false
var is_attacking: bool = false
var start_hurtbox_x: float = 0.0
var start_character_x: float = 0.0
var anim_player_finished: bool = false
var anim_sprite_finished: bool = false
var original_speed_scale: float = BASE_SPEED

# --- Estado del Z ---
var is_playing_z: bool = false
var z_current_part: int = 1
var z_reentry_cooldown: float = 0.0  # Evita reiniciar el Z justo al ser golpeado

# --- Estado de combos y teclas guardadas ---
var w_pressed_time: float = 0.0
var combo_window: float = 0.25
var a_combo_step: int = 0
var a_combo_window_timer: float = 0.0
var d_combo_step: int = 0
var d_combo_window_timer: float = 0.0
var buffered_input: String = ""
var input_buffer_timer: float = 0.0


# =====================================================================
# INICIO Y BUCLE PRINCIPAL
# =====================================================================

func _ready() -> void:
	original_speed_scale = BASE_SPEED * speed_multiplier
	_set_speed(original_speed_scale)
	anim_sprite.animation_finished.connect(_on_anim_sprite_finished)
	anim_player.animation_finished.connect(_on_anim_player_finished)
	anim_sprite.play("Idle")

	# Espera un frame para que los demas nodos ya esten en sus grupos
	await get_tree().process_frame

	barra_vida = get_tree().get_first_node_in_group("barra_vida")
	if not barra_vida:
		push_warning("Ryugan: no se encontro la barra de vida")

	enemy = get_tree().get_first_node_in_group("enemy")
	if enemy and enemy.has_signal("enemy_died"):
		enemy.enemy_died.connect(_on_enemy_died)


func _process(delta: float) -> void:
	_update_draw_order()
	clamp_position()
	_update_timers(delta)
	_capture_buffered_input(delta)

	if is_playing_z or is_walking or is_attacking or is_hitstun:
		return

	if _consume_buffered_input():
		return

	_read_input()


# Al atacar, Ryugan se dibuja por delante del enemigo
func _update_draw_order() -> void:
	if is_attacking or is_playing_z:
		var enemy_z: int = int(enemy.global_position.y) if is_instance_valid(enemy) else 0
		z_index = max(int(global_position.y), enemy_z) + 50
	else:
		z_index = int(global_position.y)


func _update_timers(delta: float) -> void:
	if a_combo_window_timer > 0.0:
		a_combo_window_timer -= delta
		if a_combo_window_timer <= 0.0:
			_reset_a_combo()

	if d_combo_window_timer > 0.0:
		d_combo_window_timer -= delta
		if d_combo_window_timer <= 0.0:
			_reset_d_combo()

	if z_reentry_cooldown > 0.0:
		z_reentry_cooldown -= delta


# =====================================================================
# ENTRADA DEL JUGADOR
# =====================================================================

func _read_input() -> void:
	var current_time: float = Time.get_ticks_msec() / 1000.0
	var time_since_w: float = current_time - w_pressed_time

	# Combinaciones W + direccion
	if time_since_w > 0 and time_since_w < combo_window:
		if Input.is_action_just_pressed("ui_up"):
			w_pressed_time = 0
			attack("Tecla_WA")
			return
		if Input.is_action_just_pressed("ui_down"):
			w_pressed_time = 0
			attack("Tecla_WABajo")
			return

	if Input.is_action_just_pressed("tecla_z"):
		play_z_animation()
	elif Input.is_action_just_pressed("tecla_a"):
		handle_a_combo_input()
	elif Input.is_action_just_pressed("tecla_d"):
		handle_d_combo_input()
	elif Input.is_action_just_pressed("tecla_w"):
		w_pressed_time = current_time
	elif w_pressed_time > 0 and time_since_w >= combo_window:
		# Paso la ventana sin direccion: W sola
		w_pressed_time = 0
		attack("Tecla_W")
	elif Input.is_action_pressed("ui_right"):
		walk_right()
	elif Input.is_action_pressed("ui_left"):
		walk_left()
	elif not anim_sprite.is_playing() or anim_sprite.animation != "Idle":
		anim_sprite.play("Idle")


# Guarda A, D o Z si se pulsan mientras Ryugan esta ocupado
func _capture_buffered_input(delta: float) -> void:
	if input_buffer_timer > 0.0:
		input_buffer_timer -= delta
		if input_buffer_timer <= 0.0:
			buffered_input = ""

	if is_hitstun or not (is_playing_z or is_walking or is_attacking):
		return

	for action in ["tecla_z", "tecla_a", "tecla_d"]:
		if Input.is_action_just_pressed(action):
			buffered_input = action
			input_buffer_timer = input_buffer_time
			return


# Ejecuta la tecla guardada. Devuelve true si habia una
func _consume_buffered_input() -> bool:
	if buffered_input == "" or input_buffer_timer <= 0.0:
		buffered_input = ""
		return false

	var action: String = buffered_input
	_clear_buffer()

	match action:
		"tecla_z":
			play_z_animation()
		"tecla_a":
			handle_a_combo_input()
		"tecla_d":
			handle_d_combo_input()
	return true


func _clear_buffer() -> void:
	buffered_input = ""
	input_buffer_timer = 0.0


# =====================================================================
# COMBOS
# =====================================================================

func handle_a_combo_input() -> void:
	a_combo_window_timer = 0.0
	_reset_d_combo()

	var step: int = a_combo_step
	attack(A_COMBO[step])
	a_combo_step = (step + 1) % A_COMBO.size()


func handle_d_combo_input() -> void:
	# Despues de AAA, la D lanza el rematador
	if a_combo_step == 3 and a_combo_window_timer > 0.0:
		_reset_a_combo()
		_reset_d_combo()
		attack("AAAD")
		return

	_reset_a_combo()
	var step: int = d_combo_step
	attack("Tecla_D" if step == 0 else "DD")
	d_combo_step = 1 if step == 0 else 0
	d_combo_window_timer = 0.0  # La ventana empieza al terminar el golpe


func _reset_a_combo() -> void:
	a_combo_step = 0
	a_combo_window_timer = 0.0


func _reset_d_combo() -> void:
	d_combo_step = 0
	d_combo_window_timer = 0.0


# =====================================================================
# MOVIMIENTO
# =====================================================================

func walk_right() -> void:
	# El nombre de la animacion del sprite lleva tilde en el proyecto
	_walk(1.0, 10.0, "Camin_adelante", "Camin_Adel")


func walk_left() -> void:
	_walk(-1.0, 5.8, "Camin_Atrás", "Camin_Atras")


# direction: 1 es derecha, -1 es izquierda
func _walk(direction: float, speed: float, sprite_anim: String, player_anim: String) -> void:
	if enemy:
		var distance: float = (enemy.position.x - position.x) * direction
		if distance > 0.0 and distance <= MIN_DISTANCE_TO_ENEMY:
			return

	_reset_a_combo()
	_reset_d_combo()

	is_walking = true
	_save_start_positions()
	_set_speed(speed * speed_multiplier)

	anim_sprite.play(sprite_anim)
	if anim_player.has_animation(player_anim):
		anim_player.play(player_anim)


func _save_start_positions() -> void:
	anim_player_finished = false
	anim_sprite_finished = false
	start_character_x = position.x
	if hurtbox:
		start_hurtbox_x = hurtbox.position.x


func _set_speed(speed: float) -> void:
	anim_sprite.speed_scale = speed
	anim_player.speed_scale = speed


func clamp_position() -> void:
	position.x = clamp(position.x, LIMIT_LEFT, LIMIT_RIGHT)


# =====================================================================
# ATAQUES
# =====================================================================

func attack(anim_name: String) -> void:
	if not (anim_name in A_COMBO or anim_name == "AAAD"):
		_reset_a_combo()
	if anim_name != "Tecla_D" and anim_name != "DD":
		_reset_d_combo()

	is_attacking = true
	attack_serial += 1
	_save_start_positions()

	if ATTACK_SPEED.has(anim_name):
		_set_speed(ATTACK_SPEED[anim_name] * speed_multiplier)
	else:
		_set_speed(original_speed_scale)

	anim_sprite.play(anim_name)
	if anim_player.has_animation(anim_name):
		anim_player.play(anim_name)
	else:
		anim_player_finished = true
		push_warning("Ryugan: '%s' no existe en el AnimationPlayer" % anim_name)

	_play_attack_sound(anim_name)

	if anim_name == "Tecla_D" or anim_name == "DD":
		_code_hit(anim_name, d_hit_delay)


func _play_attack_sound(anim_name: String) -> void:
	match anim_name:
		"Tecla_A":
			_play_delayed(punch_sound, 0.8)
		"Tecla_D", "DD":
			_play_delayed(punch_sound, 0.2)
		"Tecla_W":
			_play_delayed(fireball_sound, 0.55)
		"Tecla_WA":
			_play_delayed(wa_fire_sound, 0.43)
		"Tecla_WABajo":
			_play_delayed(wab_fire_sound, 0.43)


func _play_delayed(sound: Node, delay: float) -> void:
	if sound:
		get_tree().create_timer(delay).timeout.connect(sound.play)


# Impacto de D y DD. Se cancela si empieza otro ataque o si golpean a Ryugan
func _code_hit(anim_name: String, delay: float) -> void:
	if not code_damage_enabled:
		return
	var my_serial: int = attack_serial
	await get_tree().create_timer(delay).timeout

	if my_serial != attack_serial or is_hitstun:
		return
	if not is_instance_valid(enemy) or not enemy.has_method("take_damage"):
		return
	if abs(enemy.global_position.x - global_position.x) <= code_damage_range:
		enemy.take_damage(ATTACK_DAMAGE[anim_name])


# La llama el Hitbox para saber cuanto dano hacer
func get_attack_damage() -> int:
	var current: String = String(anim_sprite.animation) if anim_sprite else ""

	var normalized: String = _normalize_anim_name(current)
	if normalized.begins_with("teclaz"):
		return Z_DAMAGE if normalized == "teclazvi" else 0

	return ATTACK_DAMAGE.get(current, DEFAULT_DAMAGE)


# =====================================================================
# ESPECIAL Z
# =====================================================================

func play_z_animation() -> void:
	if is_playing_z or z_reentry_cooldown > 0.0:
		return
	if _resolve_sprite_anim(Z_PARTS[0]) == "":
		push_warning("Ryugan: falta la animacion '%s'" % Z_PARTS[0])
		return

	_clear_buffer()
	_reset_a_combo()
	_reset_d_combo()

	attack_serial += 1  # Cancela impactos pendientes de ataques anteriores
	_save_start_positions()
	is_playing_z = true
	is_attacking = true
	z_current_part = 1
	_set_speed(4.0 * speed_multiplier)
	z_attack_started.emit()

	if not _play_z_part(0):
		_finish_z()


# Reproduce un tramo. Devuelve false si no se puede
func _play_z_part(part_index: int) -> bool:
	var sprite_name: String = _resolve_sprite_anim(Z_PARTS[part_index])
	if sprite_name == "":
		push_warning("Ryugan: falta la animacion '%s'" % Z_PARTS[part_index])
		return false

	var frames: SpriteFrames = anim_sprite.sprite_frames
	if frames.get_frame_count(sprite_name) == 0:
		push_warning("Ryugan: la animacion '%s' no tiene frames" % sprite_name)
		return false

	# Con loop activo nunca se emite animation_finished y el Z se traba
	frames.set_animation_loop(sprite_name, false)

	anim_sprite.stop()
	anim_sprite.play(sprite_name)

	var player_name: String = _resolve_player_anim(Z_PARTS[part_index])
	if player_name != "":
		anim_player.play(player_name)
	else:
		anim_player.stop()

	if part_index == Z_PARTS.size() - 1:
		_z_final_hit()

	return true


func _advance_z_sequence() -> void:
	if not is_playing_z:
		return

	z_current_part += 1
	if z_current_part <= Z_PARTS.size() and _play_z_part(z_current_part - 1):
		return

	_finish_z()
	anim_sprite.play("Idle")


# Unica salida del Z: final normal, aborto o golpe recibido
func _finish_z() -> void:
	is_playing_z = false
	is_attacking = false
	z_current_part = 1
	_set_speed(original_speed_scale)
	_reset_anim_player()
	if hurtbox:
		hurtbox.position.x = start_hurtbox_x
	z_attack_ended.emit()


# Devuelve Hitbox y Hurtbox a su estado inicial
func _reset_anim_player() -> void:
	anim_player.stop()
	if anim_player.has_animation("RESET"):
		anim_player.play("RESET")
		anim_player.advance(0)


# Golpe final del Z. Se cancela si golpean a Ryugan antes del impacto
func _z_final_hit() -> void:
	var my_serial: int = attack_serial
	await get_tree().create_timer(z_fallback_hit_delay).timeout

	if my_serial != attack_serial or is_hitstun:
		return
	if not is_instance_valid(enemy) or not enemy.has_method("take_damage"):
		return
	if abs(enemy.global_position.x - global_position.x) <= z_fallback_range:
		enemy.take_damage(Z_DAMAGE)


# Compara nombres sin espacios, guiones bajos ni mayusculas
func _normalize_anim_name(anim_name: String) -> String:
	return anim_name.replace(" ", "").replace("_", "").to_lower()


func _resolve_sprite_anim(wanted: String) -> String:
	if not anim_sprite or not anim_sprite.sprite_frames:
		return ""
	return _find_anim(wanted, anim_sprite.sprite_frames.get_animation_names())


func _resolve_player_anim(wanted: String) -> String:
	if not anim_player:
		return ""
	return _find_anim(wanted, anim_player.get_animation_list())


func _find_anim(wanted: String, names: PackedStringArray) -> String:
	if names.has(wanted):
		return wanted
	var target: String = _normalize_anim_name(wanted)
	for anim_name in names:
		if _normalize_anim_name(anim_name) == target:
			return anim_name
	return ""


# =====================================================================
# DANO RECIBIDO, VICTORIA Y DERROTA
# =====================================================================

func take_damage(damage: int) -> void:
	if invulnerable:
		return

	health = max(health - damage, 0)
	print("Ryugan recibio ", damage, " de dano. HP: ", health, "/", max_health)

	if barra_vida:
		barra_vida.recibir_daño(damage)

	invulnerable = true
	is_hit = true
	is_hitstun = true
	_clear_buffer()

	if (is_walking or is_attacking) and hurtbox:
		hurtbox.position.x = start_hurtbox_x
	anim_player.stop()

	if is_playing_z:
		z_reentry_cooldown = Z_REENTRY_COOLDOWN_TIME
		_finish_z()

	is_attacking = false
	is_walking = false
	anim_player_finished = false
	anim_sprite_finished = false
	_reset_a_combo()
	_reset_d_combo()

	_set_speed(original_speed_scale)
	anim_sprite.modulate = Color(1, 0.5, 0.5)
	anim_sprite.play("Hitstun")

	await get_tree().create_timer(invulnerability_time).timeout

	invulnerable = false
	is_hit = false
	is_hitstun = false
	anim_sprite.modulate = Color(1, 1, 1)

	if health <= 0:
		die()
	elif not is_attacking and not is_walking and not is_playing_z:
		anim_sprite.play("Idle")


func die() -> void:
	health = 0
	set_process(false)
	player_died.emit()
	anim_sprite.play("KOryugan")
	await anim_sprite.animation_finished
	queue_free()


func _on_enemy_died() -> void:
	set_process(false)
	if is_instance_valid(enemy):
		enemy.set_process(false)

	is_attacking = false
	is_walking = false
	is_playing_z = false
	anim_player.stop()
	anim_sprite.play("WIN")


# =====================================================================
# FIN DE ANIMACIONES
# =====================================================================

func _on_anim_sprite_finished() -> void:
	if is_playing_z:
		# Diferido para no encadenar varios tramos en el mismo frame
		call_deferred("_advance_z_sequence")
		return
	anim_sprite_finished = true
	check_both_finished()


func _on_anim_player_finished(_anim_name: String) -> void:
	if is_playing_z:
		return  # El Z avanza solo con el sprite
	anim_player_finished = true
	check_both_finished()


# Cierra un ataque o paso cuando terminan el sprite y el AnimationPlayer
func check_both_finished() -> void:
	if is_playing_z or not (anim_player_finished and anim_sprite_finished):
		return
	if not (is_walking or is_attacking):
		return

	_set_speed(original_speed_scale)
	_apply_hurtbox_movement()

	is_walking = false
	is_attacking = false
	anim_sprite.play("Idle")

	if a_combo_step > 0:
		a_combo_window_timer = A_COMBO_WINDOW
	if d_combo_step > 0:
		d_combo_window_timer = D_COMBO_WINDOW


# El desplazamiento animado del Hurtbox se traslada al personaje
func _apply_hurtbox_movement() -> void:
	if not hurtbox:
		return
	var new_x: float = start_character_x + (hurtbox.position.x - start_hurtbox_x)

	if enemy:
		var side: float = sign(enemy.position.x - position.x)
		if side == 0.0:
			side = 1.0

		# Solo se limita el avance hacia el enemigo, para no atravesarlo
		if (new_x - position.x) * side > 0.0:
			var limit_x: float = enemy.position.x - side * MIN_DISTANCE_TO_ENEMY
			if side > 0.0:
				new_x = max(min(new_x, limit_x), position.x)
			else:
				new_x = min(max(new_x, limit_x), position.x)

	position.x = new_x
	hurtbox.position.x = start_hurtbox_x
	start_character_x = new_x
