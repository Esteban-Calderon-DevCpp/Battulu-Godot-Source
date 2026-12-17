extends CharacterBody2D

# =====================================================================
# BOSS1 - Primer jefe
#
# Ritmo de pelea:
#   ACERCARSE -> AVISO -> ATAQUE -> CANSANCIO -> RETROCEDER
#
# Colores:
#   Naranja  Va a atacar. Sal del alcance.
#   Azul     Cansado. Es el momento de encadenar: no esquiva,
#            no se defiende y recibe mas dano.
#
# Etapas segun su vida:
#   1  A, AA. Se le puede interrumpir.
#   2  A, AA o D, DD. Aguanta golpes mientras ataca. Ya usa W.
#   3  Cadena larga A, AA, D, DD. Descansos mas cortos.
#
# W: si recibe 2 combos completos, la dispara al terminar el
# descanso y se aleja.
# =====================================================================

signal enemy_died

@onready var anim_sprite: AnimatedSprite2D = $AnimatedSprite2D
@onready var anim_player: AnimationPlayer = $AnimationPlayer
@onready var hurtbox: Node2D = $Hurtbox
@onready var vanish_sound: AudioStreamPlayer = get_node_or_null("vanish")
@onready var kick_sound: AudioStreamPlayer = get_node_or_null("KickSound")
@onready var aa_sound: AudioStreamPlayer = get_node_or_null("AASound")
@onready var shotgun_sound: AudioStreamPlayer = get_node_or_null("Shotgun")

# --- Ajustes visibles en el Inspector ---
# En las listas, los tres valores son las etapas 1, 2 y 3.
@export_group("Dificultad")
## Velocidad de animacion. 1.0 es normal.
@export_range(0.5, 1.5, 0.01) var speed_multiplier: float = 1.0

## Velocidad al caminar.
@export_range(0.5, 1.5, 0.05) var walk_multiplier: float = 0.85

@export_group("Etapas")
# En las listas, los tres valores son las etapas 1, 2 y 3.
## Vida (0 a 1) en la que empieza la etapa 2.
@export_range(0.0, 1.0, 0.01) var stage_2_health: float = 0.66
## Vida (0 a 1) en la que empieza la etapa 3.
@export_range(0.0, 1.0, 0.01) var stage_3_health: float = 0.33
## Aviso antes de atacar, en segundos.
@export var warning_time: PackedFloat32Array = [0.55, 0.45, 0.35]
## Pasos hacia atras despues del descanso.
@export var retreat_length: PackedInt32Array = [2, 1, 1]

@export_group("Descanso")
## Duracion del cansancio. Es la ventana para encadenarlo.
@export var tired_time: PackedFloat32Array = [3.0, 2.5, 2.0]
## Multiplica el descanso si Boss1 falla todos sus golpes.
@export_range(1.0, 2.0, 0.05) var whiff_bonus: float = 1.3
## Dano que recibe mientras esta cansado.
@export_range(1.0, 4.0, 0.25) var tired_damage_multiplier: float = 2.0
## Invulnerabilidad mientras esta cansado. Baja para que entren los combos.
@export_range(0.02, 0.4, 0.01) var tired_invulnerability: float = 0.1
## Al levantarse aguanta golpes este tiempo, para que no lo encierres.
@export var wake_up_armor: float = 1.2

@export_group("Defensa")
## Probabilidad de esquivar mientras se acerca. Maximo una vez por ciclo.
@export var dodge_chance: PackedFloat32Array = [0.1, 0.2, 0.3]
## Distancia a la que un ataque de Ryugan se considera peligroso.
@export var danger_range: float = 220.0
## Combos completos recibidos para usar la W.
@export_range(1, 5, 1) var overwhelm_combos: int = 2
## Tiempo maximo en el que deben llegar esos combos, en segundos.
@export var overwhelm_window: float = 6.0
## Ataques de Ryugan que cierran un combo.
@export var combo_finishers: PackedStringArray = ["AAAA", "AAAD", "DD"]
## Espera minima entre dos W. La etapa 1 no usa W.
@export var w_cooldown: PackedFloat32Array = [7.0, 6.0, 4.5]
## Durante la W recibe dano pero no se interrumpe.
@export var w_has_armor: bool = true

@export_group("Colision")
## Distancia minima entre las Hurtbox durante los ataques con avance.
@export_range(20.0, 200.0, 1.0) var hurtbox_stop_gap: float = 80.0
## Ataques que se frenan al llegar a Ryugan.
@export var attacks_stop_at_player: PackedStringArray = ["DD"]

@export_group("Efecto W")
## Mayor que el del fondo y menor que el de los peleadores.
@export var w_flash_z_index: int = 10
@export_range(0.0, 0.5, 0.01) var w_flash_fade_in: float = 0.08
@export_range(0.0, 0.5, 0.01) var w_flash_fade_out: float = 0.15

@export_group("Depuracion")
## Muestra en consola las etapas y decisiones.
@export var show_debug: bool = false

# --- Constantes ---
const ATTACK_RANGE: float = 140.0
const SAFE_DISTANCE: float = 260.0
const MIN_DISTANCE_TO_PLAYER: float = 80.0
const LIMIT_LEFT: float = 100.0
const LIMIT_RIGHT: float = 1100.0

# Secuencias posibles en cada etapa
const PATTERNS: Array = [
	[["Tecla_A", "AA"]],
	[["Tecla_A", "AA"], ["Tecla_D", "DD"]],
	[["Tecla_A", "AA", "Tecla_D", "DD"], ["Tecla_D", "DD"]],
]
const COLOR_NORMAL: Color = Color(1, 1, 1)
const COLOR_HIT: Color = Color(1, 0.5, 0.5)
const ATTACK_DAMAGE: Dictionary = {
	"Tecla_A": 10, "Tecla_D": 15, "AA": 18, "DD": 22, "W": 45,
}
const DEFAULT_DAMAGE: int = 10

enum State { APPROACH, WARNING, ATTACK, TIRED, RETREAT }

# --- Estado de combate ---
var enemy_health: int = 2500
var enemy_max_health: int = 2500
var enemy_invulnerable: bool = false
var enemy_invulnerability_time: float = 0.4
var enemy_is_hit: bool = false
var enemy_is_hitstun: bool = false
var ai_disabled: bool = false
var barra_vida = null
var player: CharacterBody2D = null

# --- Estado de animacion ---
var is_walking: bool = false
var is_attacking: bool = false
var start_hurtbox_x: float = 0.0
var start_character_x: float = 0.0
var anim_player_finished: bool = false
var anim_sprite_finished: bool = false
var original_speed_scale: float = 2.4
var walk_speed_scale: float = 3.8
var attack_speed_scale_light: float = 3.4
var attack_speed_scale_special: float = 3.0
var attack_speed_scale_combo: float = 3.6
var action_token: int = 0  # Identifica la accion para el seguro anti atasco
var action_side: float = 1.0  # 1 jugador a la derecha, -1 a la izquierda
var last_hurtbox_gap: float = 9999.0
var current_attack_name: String = ""
var white_overlay: ColorRect = null
var white_tween: Tween = null
var white_active: bool = false

# --- Estado de la IA ---
var stage: int = 0  # 0, 1, 2 son las etapas 1, 2, 3
var state: State = State.APPROACH
var state_timer: float = 0.0  # Duracion del aviso y del descanso
var armor_timer: float = 0.0
var retreat_steps: int = 0
var pattern: Array = []
var pattern_step: int = 0
var player_health_before: int = 0
var has_dodged: bool = false
var w_timer: float = 0.0
var recent_combos: Array[float] = []  # Momento de cada combo completo recibido
var last_hit_time: float = -100.0
var last_player_anim: String = ""
var player_was_attacking: bool = false
var danger_timer: float = 0.0  # Hay un ataque de Ryugan por esquivar


# =====================================================================
# INICIO Y BUCLE PRINCIPAL
# =====================================================================

func _ready() -> void:
	add_to_group("enemy")
	_disable_action_loops()

	original_speed_scale *= speed_multiplier
	walk_speed_scale *= speed_multiplier * walk_multiplier
	attack_speed_scale_light *= speed_multiplier
	attack_speed_scale_special *= speed_multiplier
	attack_speed_scale_combo *= speed_multiplier

	_set_speed(original_speed_scale)
	anim_sprite.animation_finished.connect(_on_anim_sprite_finished)
	anim_player.animation_finished.connect(_on_anim_player_finished)
	anim_sprite.play("Idle")

	# Espera un frame para que los demas nodos ya esten en sus grupos
	await get_tree().process_frame

	player = get_tree().get_first_node_in_group("player")
	if player:
		_connect_player_signals()
	else:
		push_warning("Boss1: no se encontro al jugador")

	barra_vida = get_tree().get_first_node_in_group("barra_vida_enemigo")
	if not barra_vida:
		push_warning("Boss1: no se encontro la barra de vida")


# Una animacion en loop nunca termina y deja al personaje trabado
func _disable_action_loops() -> void:
	for anim_name in anim_sprite.sprite_frames.get_animation_names():
		if anim_name != "Idle":
			anim_sprite.sprite_frames.set_animation_loop(anim_name, false)
	for anim_name in anim_player.get_animation_list():
		if anim_name != "Idle" and anim_name != "RESET":
			anim_player.get_animation(anim_name).loop_mode = Animation.LOOP_NONE


func _connect_player_signals() -> void:
	if player.has_signal("player_died"):
		player.player_died.connect(_on_player_died)
	if player.has_signal("z_attack_started"):
		player.z_attack_started.connect(_on_player_z_started)
	if player.has_signal("z_attack_ended"):
		player.z_attack_ended.connect(_on_player_z_ended)


func _process(delta: float) -> void:
	z_index = int(global_position.y)
	clamp_position()

	if ai_disabled or not is_instance_valid(player):
		return

	w_timer -= delta
	danger_timer -= delta
	armor_timer -= delta
	_update_stage()
	_watch_player()

	# El descanso sigue corriendo aunque lo esten golpeando
	if state == State.TIRED:
		state_timer -= delta

	if is_walking or is_attacking or enemy_is_hitstun:
		return

	match state:
		State.APPROACH:
			_do_approach()
		State.WARNING:
			_do_warning(delta)
		State.ATTACK:
			_do_attack()
		State.TIRED:
			_do_tired()
		State.RETREAT:
			_do_retreat()


# =====================================================================
# ETAPAS Y DEFENSA
# =====================================================================

func _update_stage() -> void:
	var ratio: float = float(enemy_health) / float(enemy_max_health)
	var new_stage: int = 0
	if ratio <= stage_3_health:
		new_stage = 2
	elif ratio <= stage_2_health:
		new_stage = 1

	if new_stage != stage:
		stage = new_stage
		_log("Etapa " + str(stage + 1))


# Vigila los ataques de Ryugan: para esquivar y para contar combos
func _watch_player() -> void:
	var attacking: bool = player.get("is_attacking") == true
	if attacking and not player_was_attacking and get_distance_to_player() <= danger_range:
		if randf() < dodge_chance[stage]:
			danger_timer = 0.3
	player_was_attacking = attacking
	_count_combo()


# Cuenta un combo cuando Ryugan lanza el remate y ya venia conectando golpes
func _count_combo() -> void:
	var sprite: AnimatedSprite2D = player.get_node_or_null("AnimatedSprite2D")
	if not sprite:
		return

	var anim: String = String(sprite.animation)
	if anim == last_player_anim:
		return
	last_player_anim = anim

	var was_hit: bool = _now() - last_hit_time <= 1.2
	if combo_finishers.has(anim) and was_hit and get_distance_to_player() <= danger_range:
		recent_combos.append(_now())
		_log("Combos recibidos: " + str(recent_combos.size()))


func _is_overwhelmed() -> bool:
	var limit: float = _now() - overwhelm_window
	recent_combos = recent_combos.filter(func(time: float) -> bool: return time >= limit)
	return stage >= 1 and recent_combos.size() >= overwhelm_combos


# Dispara la W y se aleja si ya recibio suficientes combos
func _try_use_w() -> bool:
	if not _is_overwhelmed() or w_timer > 0.0:
		return false
	_log("Abrumado: W y retroceso")
	w_timer = w_cooldown[stage]
	recent_combos.clear()
	_start_retreat(3)
	execute_attack("W")
	return true


# =====================================================================
# CICLO DE COMBATE
# =====================================================================

func _do_approach() -> void:
	if _try_use_w():
		return

	if danger_timer > 0.0 and not has_dodged and not _is_cornered():
		_log("Esquiva")
		has_dodged = true
		danger_timer = 0.0
		_start_retreat(1)
	elif get_distance_to_player() > ATTACK_RANGE:
		move_towards_player()
	else:
		_set_state(State.WARNING)
		state_timer = warning_time[stage]


# Quieto y en naranja: avisa que va a atacar
func _do_warning(delta: float) -> void:
	anim_sprite.play("Idle")
	state_timer -= delta
	if state_timer > 0.0:
		return

	pattern = PATTERNS[stage].pick_random()
	pattern_step = 0
	player_health_before = _player_health()
	_set_state(State.ATTACK)


func _do_attack() -> void:
	# Si Ryugan sale del alcance, corta la secuencia
	var player_left: bool = pattern_step > 0 and get_distance_to_player() > ATTACK_RANGE + 40.0

	if pattern_step < pattern.size() and not player_left:
		execute_attack(pattern[pattern_step])
		pattern_step += 1
		return

	_set_state(State.TIRED)
	state_timer = tired_time[stage]
	if _player_health() >= player_health_before:
		state_timer *= whiff_bonus


# Ventana de castigo: quieto y en azul
func _do_tired() -> void:
	anim_sprite.play("Idle")
	if state_timer > 0.0:
		return

	armor_timer = wake_up_armor
	_set_state(State.RETREAT)
	if not _try_use_w():
		_start_retreat(retreat_length[stage])


func _start_retreat(steps: int) -> void:
	_set_state(State.RETREAT)
	retreat_steps = steps


func _do_retreat() -> void:
	if _try_use_w():
		return

	if retreat_steps <= 0 or _is_cornered() or get_distance_to_player() >= SAFE_DISTANCE:
		_set_state(State.APPROACH)
		return
	retreat_steps -= 1
	move_away_from_player()


func _set_state(new_state: State) -> void:
	# Al terminar un ataque vuelve a estar disponible la esquiva
	if new_state == State.TIRED:
		has_dodged = false
	state = new_state
	_log(State.keys()[state])


# Si tiene armadura recibe dano sin interrumpirse
func _has_armor() -> bool:
	if state == State.TIRED:
		return false
	if armor_timer > 0.0:
		return true
	if w_has_armor and is_attacking and current_attack_name == "W":
		return true
	return stage >= 1 and (state == State.WARNING or state == State.ATTACK)


func _player_health() -> int:
	var value = player.get("health")
	return value if value != null else 0


func get_distance_to_player() -> float:
	if not is_instance_valid(player):
		return 999999.0
	return abs(player.global_position.x - global_position.x)


func _is_cornered() -> bool:
	if player.global_position.x < global_position.x:
		return position.x >= LIMIT_RIGHT - 10.0
	return position.x <= LIMIT_LEFT + 10.0


# =====================================================================
# MOVIMIENTO Y ATAQUES
# =====================================================================

func move_towards_player() -> void:
	if player.global_position.x < global_position.x:
		walk_left()
	else:
		walk_right()


func move_away_from_player() -> void:
	if player.global_position.x < global_position.x:
		walk_right()
	else:
		walk_left()


func walk_left() -> void:
	_start_walk("Camin_Adelante")


func walk_right() -> void:
	_start_walk("Camin_Atras")


func _start_walk(anim_name: String) -> void:
	current_attack_name = ""
	_begin_action(walk_speed_scale)
	is_walking = true
	_play_action(anim_name)


func execute_attack(anim_name: String) -> void:
	current_attack_name = anim_name
	var speed: float = attack_speed_scale_combo
	match anim_name:
		"Tecla_A", "Tecla_D":
			speed = attack_speed_scale_light
		"W":
			speed = attack_speed_scale_special
			_set_white_screen(true)

	_begin_action(speed)
	is_attacking = true
	_play_action(anim_name)

	match anim_name:
		"Tecla_A", "DD":
			_play_sound(vanish_sound)
		"Tecla_D":
			_play_sound(kick_sound)
		"AA":
			_play_sound(aa_sound)
		"W":
			_play_sound(shotgun_sound)


# Guarda las posiciones iniciales antes de caminar o atacar
func _begin_action(speed: float) -> void:
	anim_player_finished = false
	anim_sprite_finished = false
	start_character_x = position.x
	_set_speed(speed)
	if hurtbox:
		start_hurtbox_x = hurtbox.position.x
	if is_instance_valid(player) and hurtbox:
		action_side = 1.0 if player.global_position.x >= global_position.x else -1.0
		last_hurtbox_gap = _get_hurtbox_gap()


func _play_action(anim_name: String) -> void:
	anim_sprite.play(anim_name)
	if anim_player.has_animation(anim_name):
		anim_player.play(anim_name)
	else:
		anim_player_finished = true
		push_warning("Boss1: '%s' no existe en el AnimationPlayer" % anim_name)
	_start_action_watchdog(anim_name)


# Seguro anti atasco: cierra la accion si la animacion no avisa que termino
func _start_action_watchdog(anim_name: String) -> void:
	action_token += 1
	var my_token: int = action_token

	var length: float = 0.5
	if anim_player.has_animation(anim_name):
		length = max(length, anim_player.get_animation(anim_name).length)
	var frames: SpriteFrames = anim_sprite.sprite_frames
	if frames.has_animation(anim_name) and frames.get_animation_speed(anim_name) > 0:
		length = max(length, frames.get_frame_count(anim_name) / frames.get_animation_speed(anim_name))

	await get_tree().create_timer(length / max(anim_sprite.speed_scale, 0.1) + 0.4).timeout

	if my_token == action_token and (is_walking or is_attacking):
		push_warning("Boss1: '%s' no termino a tiempo" % anim_name)
		complete_action()


func _set_speed(speed: float) -> void:
	anim_sprite.speed_scale = speed
	anim_player.speed_scale = speed


func _play_sound(sound: AudioStreamPlayer) -> void:
	if sound:
		sound.play()


# La llama el Hitbox para saber cuanto dano hacer
func get_attack_damage() -> int:
	return ATTACK_DAMAGE.get(String(anim_sprite.animation), DEFAULT_DAMAGE)


# =====================================================================
# FIN DE ACCIONES
# =====================================================================

func _on_anim_sprite_finished() -> void:
	anim_sprite_finished = true
	_check_action_finished()


func _on_anim_player_finished(_anim_name: String) -> void:
	if is_attacking or is_walking:
		anim_player_finished = true
		_check_action_finished()


func _check_action_finished() -> void:
	if (is_walking or is_attacking) and anim_sprite_finished and anim_player_finished:
		complete_action()


# El desplazamiento animado del Hurtbox se traslada al personaje
func complete_action() -> void:
	if not (is_walking or is_attacking):
		return

	if hurtbox:
		var new_x: float = start_character_x + (hurtbox.position.x - start_hurtbox_x)

		# No pasar al otro lado del jugador
		if is_instance_valid(player):
			if (player.position.x - new_x) * action_side < MIN_DISTANCE_TO_PLAYER:
				new_x = player.position.x - action_side * MIN_DISTANCE_TO_PLAYER

		position.x = new_x
		hurtbox.position.x = start_hurtbox_x

	_set_white_screen(false)
	_set_speed(original_speed_scale)
	is_walking = false
	is_attacking = false
	anim_sprite.play("Idle")


# =====================================================================
# FRENO EN LA HURTBOX DE RYUGAN
# =====================================================================

# Distancia hacia el jugador entre las Hurtbox. Negativa si ya cruzo
func _get_hurtbox_gap() -> float:
	var box: Node2D = player.get_node_or_null("Hurtbox")
	var player_x: float = box.global_position.x if box else player.global_position.x
	return (player_x - hurtbox.global_position.x) * action_side


func _physics_process(_delta: float) -> void:
	if not is_instance_valid(player) or not hurtbox or enemy_is_hitstun or not is_attacking:
		return
	if not attacks_stop_at_player.has(current_attack_name):
		return

	var gap: float = _get_hurtbox_gap()
	# Frena solo si esta bajo el minimo y sigue acercandose
	if gap < hurtbox_stop_gap and gap < last_hurtbox_gap:
		_stop_at_player(gap)
	else:
		last_hurtbox_gap = gap


func _stop_at_player(gap: float) -> void:
	var deficit: float = hurtbox_stop_gap - gap
	var offset: float = hurtbox.position.x - start_hurtbox_x - action_side * deficit
	anim_player.stop()
	hurtbox.position.x = start_hurtbox_x + offset
	complete_action()


# =====================================================================
# DANO RECIBIDO, VICTORIA Y DERROTA
# =====================================================================

func take_damage(damage: int) -> void:
	if enemy_invulnerable:
		return

	# Los tramos I a V del Z pegan con 0: solo se ve el golpe.
	# No activan invulnerabilidad, para que el golpe final entre.
	if damage <= 0:
		_flinch()
		return

	var tired: bool = state == State.TIRED
	if tired:
		damage = roundi(damage * tired_damage_multiplier)

	enemy_health = max(enemy_health - damage, 0)
	print("Boss1 recibio ", damage, " de dano. HP: ", enemy_health, "/", enemy_max_health)

	if barra_vida:
		barra_vida.recibir_daño(damage)

	enemy_invulnerable = true
	enemy_is_hit = true
	last_hit_time = _now()

	var armored: bool = enemy_health > 0 and _has_armor()
	if armored:
		anim_sprite.modulate = COLOR_HIT
	else:
		enemy_is_hitstun = true
		_interrupt_action()

	var wait: float = tired_invulnerability if tired else enemy_invulnerability_time
	await get_tree().create_timer(wait).timeout

	enemy_invulnerable = false
	enemy_is_hit = false
	anim_sprite.modulate = COLOR_NORMAL
	if not armored:
		enemy_is_hitstun = false

	if enemy_health <= 0:
		die()
	elif not is_attacking and not is_walking:
		anim_sprite.play("Idle")


# Cancela lo que este haciendo y muestra la animacion de golpe
func _interrupt_action() -> void:
	var was_busy: bool = is_walking or is_attacking
	anim_player.stop()
	if was_busy and hurtbox:
		hurtbox.position.x = start_hurtbox_x

	_set_white_screen(false)
	is_walking = false
	is_attacking = false
	# En la etapa 1 un golpe cancela el aviso o el ataque
	if state == State.WARNING or state == State.ATTACK:
		state = State.APPROACH

	_set_speed(original_speed_scale)
	anim_sprite.modulate = COLOR_HIT
	anim_sprite.play("Hitstun")


# Reaccion visual a un golpe sin dano
func _flinch() -> void:
	_interrupt_action()
	await get_tree().create_timer(0.15).timeout
	if not enemy_is_hitstun:
		anim_sprite.modulate = COLOR_NORMAL


func die() -> void:
	enemy_health = 0
	set_process(false)
	_set_white_screen(false)
	enemy_died.emit()
	anim_sprite.play("KO")
	await anim_sprite.animation_finished
	queue_free()


func _on_player_died() -> void:
	set_process(false)
	_set_white_screen(false)
	is_attacking = false
	is_walking = false
	anim_sprite.play("WIN")


# =====================================================================
# Z DE RYUGAN
# =====================================================================

func _on_player_z_started() -> void:
	ai_disabled = true


func _on_player_z_ended() -> void:
	ai_disabled = false
	player_was_attacking = false
	danger_timer = 0.0
	# Si el Z no llego a pegar, sale de la pose de golpe
	if not enemy_is_hitstun and not is_walking and not is_attacking and enemy_health > 0:
		anim_sprite.play("Idle")


# =====================================================================
# EFECTO DE FONDO BLANCO
# =====================================================================

func _set_white_screen(enabled: bool) -> void:
	if enabled == white_active:
		return
	if enabled and not is_instance_valid(white_overlay):
		white_overlay = ColorRect.new()
		white_overlay.color = Color.WHITE
		white_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
		white_overlay.position = Vector2(-5000, -5000)
		white_overlay.size = Vector2(10000, 10000)
		white_overlay.z_as_relative = false
		white_overlay.z_index = w_flash_z_index
		white_overlay.modulate.a = 0.0
		get_parent().add_child(white_overlay)
	if not is_instance_valid(white_overlay):
		return

	white_active = enabled
	if white_tween:
		white_tween.kill()
	white_tween = create_tween()
	var alpha: float = 1.0 if enabled else 0.0
	var time: float = w_flash_fade_in if enabled else w_flash_fade_out
	white_tween.tween_property(white_overlay, "modulate:a", alpha, time)


func _exit_tree() -> void:
	if is_instance_valid(white_overlay):
		white_overlay.queue_free()


# =====================================================================
# UTILIDADES
# =====================================================================

func clamp_position() -> void:
	position.x = clamp(position.x, LIMIT_LEFT, LIMIT_RIGHT)


func _now() -> float:
	return Time.get_ticks_msec() / 1000.0


func _log(message: String) -> void:
	if show_debug:
		print("Boss1 - ", message)
