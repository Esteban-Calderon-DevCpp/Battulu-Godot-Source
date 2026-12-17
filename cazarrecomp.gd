extends CharacterBody2D

# =====================================================================
# CAZARRECOMPENSAS - Enemigo frio y calculador
#
# Alterna dos ventanas de tiempo:
#   ESPACIO   Toma distancia, observa y espera un error.
#   OFENSIVA  Entra y ataca con combos.
#
# Combos:
#   A, AA, AAA   Combo principal. AAA solo sale si el jugador sigue en rango.
#   D, DD        Variante corta.
#
# Castiga: si Ryugan falla un ataque cerca, responde con el combo A.
# Acorralado contra un borde: pasa a la ofensiva.
# =====================================================================

signal enemy_died

@onready var anim_sprite: AnimatedSprite2D = $AnimatedSprite2D
@onready var anim_player: AnimationPlayer = $AnimationPlayer
@onready var hurtbox: Node2D = $Hurtbox
@onready var punch_sound: AudioStreamPlayer = get_node_or_null("PunchSound")
@onready var kick_sound: AudioStreamPlayer = get_node_or_null("Kicksound")
@onready var vanish_sound: AudioStreamPlayer = get_node_or_null("vanish")
@onready var shotgun_sound: AudioStreamPlayer = get_node_or_null("shotgun")

# --- Ajustes visibles en el Inspector ---
@export_group("Dificultad")
## Velocidad de animacion. 1.0 es normal.
@export_range(0.5, 1.5, 0.01) var speed_multiplier: float = 1.0

@export_group("Personalidad")
## Duracion de la ventana de espacio, en segundos.
@export_range(0.5, 5.0, 0.1) var spacing_time: float = 1.8
## Duracion de la ventana ofensiva, en segundos.
@export_range(0.5, 6.0, 0.1) var pressure_time: float = 3.0
## Distancia que busca mientras toma espacio.
@export_range(150.0, 400.0, 5.0) var spacing_distance: float = 240.0
## Tiempo que tarda en castigar un error.
@export_range(0.0, 0.5, 0.01) var reaction_time: float = 0.12
## Probabilidad de usar el combo A en la ofensiva. El resto es D, DD.
@export_range(0.0, 1.0, 0.05) var a_combo_chance: float = 0.8
## Golpes recibidos antes de retirarse a tomar espacio.
@export_range(1, 5, 1) var hits_before_retreat: int = 2

@export_group("Ataque AAA")
@export var aaa_damage: int = 30
## Alcance y momento del impacto. Solo se usan si AAA no esta en el AnimationPlayer.
@export var aaa_range: float = 180.0
@export_range(0.0, 1.0, 0.01) var aaa_hit_delay: float = 0.2

@export_group("Depuracion")
## Muestra en consola las ventanas y los ataques.
@export var show_debug: bool = false

# --- Constantes ---
const ATTACK_RANGE: float = 140.0
const MIN_DISTANCE_TO_PLAYER: float = 80.0
const LIMIT_LEFT: float = 100.0
const LIMIT_RIGHT: float = 1100.0
const PUNISH_MEMORY: float = 0.35  # Cuanto dura la oportunidad de castigo

const COMBOS: Dictionary = {
	"A": ["Tecla_A", "AA", "AAA"],
	"D": ["Tecla_D", "DD"],
}
const ATTACK_DAMAGE: Dictionary = {"Tecla_A": 10, "Tecla_D": 15, "AA": 18, "DD": 22}
const DEFAULT_DAMAGE: int = 10

enum Phase { SPACING, PRESSURE }

# --- Estado de combate ---
var enemy_health: int = 320
var enemy_max_health: int = 320
var enemy_invulnerable: bool = false
var enemy_invulnerability_time: float = 0.4
var enemy_is_hit: bool = false
var enemy_is_hitstun: bool = false
var ai_disabled: bool = false
var barra_vida = null
var player: CharacterBody2D = null
var attack_serial: int = 0  # Permite cancelar impactos pendientes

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
var attack_speed_scale_combo: float = 3.6

# --- Estado de la IA ---
var phase: Phase = Phase.SPACING
var phase_timer: float = 0.0
var think_timer: float = 0.0
var punish_timer: float = 0.0
var hits_taken: int = 0
var combo_path: String = ""  # Vacio si no hay combo en curso
var combo_step: int = 0
var player_was_attacking: bool = false


# =====================================================================
# INICIO Y BUCLE PRINCIPAL
# =====================================================================

func _ready() -> void:
	add_to_group("enemy")

	original_speed_scale *= speed_multiplier
	walk_speed_scale *= speed_multiplier
	attack_speed_scale_light *= speed_multiplier
	attack_speed_scale_combo *= speed_multiplier

	_set_speed(original_speed_scale)
	anim_sprite.animation_finished.connect(_on_anim_sprite_finished)
	anim_player.animation_finished.connect(_on_anim_player_finished)
	anim_sprite.play("Idle")

	# Un ataque en loop nunca termina y deja al personaje trabado
	for chain in COMBOS.values():
		for anim_name in chain:
			if anim_sprite.sprite_frames.has_animation(anim_name):
				anim_sprite.sprite_frames.set_animation_loop(anim_name, false)

	# Espera un frame para que los demas nodos ya esten en sus grupos
	await get_tree().process_frame

	player = get_tree().get_first_node_in_group("player")
	if player:
		_connect_player_signals()
	else:
		push_warning("Cazarrecompensas: no se encontro al jugador")

	barra_vida = get_tree().get_first_node_in_group("barra_vida_enemigo")
	if not barra_vida:
		push_warning("Cazarrecompensas: no se encontro la barra de vida")

	_start_phase(Phase.SPACING)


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

	_watch_player(delta)
	phase_timer -= delta
	think_timer -= delta

	if is_walking or is_attacking or enemy_is_hitstun:
		return

	if combo_path != "":
		_continue_combo()
	elif think_timer <= 0.0:
		_think()


# =====================================================================
# DECISIONES
# =====================================================================

# Detecta el final de un ataque del jugador: ahi queda expuesto
func _watch_player(delta: float) -> void:
	punish_timer -= delta
	var attacking: bool = player.get("is_attacking") == true
	if player_was_attacking and not attacking:
		punish_timer = PUNISH_MEMORY
		think_timer = min(think_timer, reaction_time)
	player_was_attacking = attacking


func _think() -> void:
	var distance: float = get_distance_to_player()

	# Castigo: vale en cualquier ventana
	if punish_timer > 0.0 and distance <= ATTACK_RANGE:
		punish_timer = 0.0
		if phase != Phase.PRESSURE:
			_start_phase(Phase.PRESSURE)
		_start_combo("A")
		return

	if phase == Phase.SPACING:
		_think_spacing(distance)
	else:
		_think_pressure(distance)


func _think_spacing(distance: float) -> void:
	if phase_timer <= 0.0:
		_start_phase(Phase.PRESSURE)
	elif _is_cornered() and distance < spacing_distance:
		_start_phase(Phase.PRESSURE)
	elif distance < spacing_distance - 30.0:
		move_away_from_player()
	elif distance > spacing_distance + 80.0:
		move_towards_player()
	else:
		# Quieto, observando
		anim_sprite.play("Idle")
		think_timer = 0.1


func _think_pressure(distance: float) -> void:
	if phase_timer <= 0.0:
		_start_phase(Phase.SPACING)
	elif distance > ATTACK_RANGE:
		move_towards_player()
	else:
		_start_combo("A" if randf() < a_combo_chance else "D")


func _start_phase(new_phase: Phase) -> void:
	phase = new_phase
	hits_taken = 0

	# Si va perdiendo, la ofensiva dura mas; si va ganando, se toma su tiempo
	var urgency: float = _health_gap()
	if phase == Phase.PRESSURE:
		phase_timer = pressure_time * (1.0 + urgency * 0.4)
	else:
		phase_timer = spacing_time * (1.0 - urgency * 0.4)
	phase_timer *= randf_range(0.8, 1.2)
	_log("Ventana: " + ("OFENSIVA" if phase == Phase.PRESSURE else "ESPACIO"))


# Positivo si el jugador va ganando
func _health_gap() -> float:
	if not is_instance_valid(player) or not ("health" in player and "max_health" in player):
		return 0.0
	var player_ratio: float = float(player.health) / float(player.max_health)
	return clamp(player_ratio - float(enemy_health) / float(enemy_max_health), -1.0, 1.0)


func _is_cornered() -> bool:
	if player.position.x < position.x:
		return position.x >= LIMIT_RIGHT - 10.0
	return position.x <= LIMIT_LEFT + 10.0


func get_distance_to_player() -> float:
	if not is_instance_valid(player):
		return 999999.0
	return abs(player.position.x - position.x)


# =====================================================================
# COMBOS Y ATAQUES
# =====================================================================

func _start_combo(path: String) -> void:
	combo_path = path
	combo_step = 0
	_continue_combo()


# Lanza el siguiente golpe. Si el jugador se salio, corta el combo
func _continue_combo() -> void:
	var chain: Array = COMBOS[combo_path]

	if combo_step > 0 and get_distance_to_player() > ATTACK_RANGE:
		_end_combo()
		return

	if not execute_attack(chain[combo_step]):
		_end_combo()
		return

	combo_step += 1
	if combo_step >= chain.size():
		_end_combo()


func _end_combo() -> void:
	combo_path = ""
	combo_step = 0
	think_timer = 0.25  # Pausa para evaluar antes del siguiente movimiento


func execute_attack(anim_name: String) -> bool:
	if not anim_sprite.sprite_frames.has_animation(anim_name):
		push_warning("Cazarrecompensas: falta la animacion '%s'" % anim_name)
		return false

	is_attacking = true
	attack_serial += 1
	_save_start_positions()
	_set_speed(attack_speed_scale_light if anim_name.begins_with("Tecla") else attack_speed_scale_combo)

	anim_sprite.play(anim_name)
	if anim_player.has_animation(anim_name):
		anim_player.play(anim_name)
	else:
		anim_player_finished = true
		if anim_name == "AAA":
			_aaa_code_hit()

	match anim_name:
		"Tecla_A":
			_play_sound(punch_sound, 0.5)
		"Tecla_D":
			_play_sound(kick_sound, 0.3)
		"AA":
			_play_sound(vanish_sound, 0.0)
		"AAA":
			_play_sound(shotgun_sound, 0.0)

	_log("Ataque: " + anim_name)
	return true


# Dano de AAA cuando no hay Hitbox animado
func _aaa_code_hit() -> void:
	var my_serial: int = attack_serial
	await get_tree().create_timer(aaa_hit_delay).timeout

	if my_serial != attack_serial or enemy_is_hitstun:
		return
	if is_instance_valid(player) and player.has_method("take_damage"):
		if get_distance_to_player() <= aaa_range:
			player.take_damage(aaa_damage)


# La llama el Hitbox para saber cuanto dano hacer
func get_attack_damage() -> int:
	var current: String = String(anim_sprite.animation)
	if current == "AAA":
		return aaa_damage
	return ATTACK_DAMAGE.get(current, DEFAULT_DAMAGE)


func _play_sound(sound: AudioStreamPlayer, delay: float) -> void:
	if not sound:
		return
	if delay <= 0.0:
		sound.play()
	else:
		get_tree().create_timer(delay).timeout.connect(sound.play)


# =====================================================================
# MOVIMIENTO
# =====================================================================

func move_towards_player() -> void:
	if player.position.x < position.x:
		walk_left()
	else:
		walk_right()


func move_away_from_player() -> void:
	if player.position.x < position.x:
		walk_right()
	else:
		walk_left()


func walk_left() -> void:
	_walk(-1.0, "Camin_Adelante")


func walk_right() -> void:
	_walk(1.0, "Camin_Atras")


# direction: 1 es derecha, -1 es izquierda
func _walk(direction: float, anim_name: String) -> void:
	# No camina si el jugador ya esta pegado en ese lado
	var distance: float = (player.position.x - position.x) * direction
	if distance > 0.0 and distance <= MIN_DISTANCE_TO_PLAYER:
		think_timer = 0.1
		return

	is_walking = true
	_save_start_positions()
	_set_speed(walk_speed_scale)

	anim_sprite.play(anim_name)
	if anim_player.has_animation(anim_name):
		anim_player.play(anim_name)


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
# FIN DE ANIMACIONES
# =====================================================================

func _on_anim_sprite_finished() -> void:
	anim_sprite_finished = true
	_finish_action()


func _on_anim_player_finished(_anim_name: String) -> void:
	if is_attacking:
		anim_player_finished = true
		_finish_action()


# El desplazamiento animado del Hurtbox se traslada al personaje
func _finish_action() -> void:
	var walk_done: bool = is_walking and anim_sprite_finished
	var attack_done: bool = is_attacking and anim_sprite_finished and anim_player_finished
	if not (walk_done or attack_done):
		return

	_set_speed(original_speed_scale)
	if hurtbox:
		var new_x: float = start_character_x + (hurtbox.position.x - start_hurtbox_x)
		# Se detiene despues de leer el avance, para que no mueva mas el Hurtbox
		anim_player.stop()

		# No atravesar al jugador
		if is_instance_valid(player) and abs(new_x - player.position.x) < MIN_DISTANCE_TO_PLAYER:
			var side: float = 1.0 if position.x > player.position.x else -1.0
			new_x = player.position.x + side * MIN_DISTANCE_TO_PLAYER

		position.x = new_x
		hurtbox.position.x = start_hurtbox_x

	is_walking = false
	is_attacking = false
	anim_sprite.play("Idle")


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

	enemy_health = max(enemy_health - damage, 0)
	print("Cazarrecompensas recibio ", damage, " de dano. HP: ", enemy_health, "/", enemy_max_health)

	if barra_vida:
		barra_vida.recibir_daño(damage)

	enemy_invulnerable = true
	enemy_is_hit = true
	enemy_is_hitstun = true
	_interrupt_action()

	hits_taken += 1
	if hits_taken >= hits_before_retreat:
		_start_phase(Phase.SPACING)

	await get_tree().create_timer(enemy_invulnerability_time).timeout

	enemy_invulnerable = false
	enemy_is_hit = false
	enemy_is_hitstun = false
	anim_sprite.modulate = Color(1, 1, 1)

	if enemy_health <= 0:
		die()
	elif not is_attacking and not is_walking:
		anim_sprite.play("Idle")


# Cancela lo que este haciendo y muestra la animacion de golpe
func _interrupt_action() -> void:
	if (is_walking or is_attacking) and hurtbox:
		hurtbox.position.x = start_hurtbox_x
	anim_player.stop()

	attack_serial += 1
	is_walking = false
	is_attacking = false
	combo_path = ""
	combo_step = 0

	_set_speed(original_speed_scale)
	anim_sprite.modulate = Color(1, 0.5, 0.5)
	anim_sprite.play("Hitstun")


# Reaccion visual a un golpe sin dano
func _flinch() -> void:
	_interrupt_action()
	await get_tree().create_timer(0.15).timeout
	if not enemy_is_hitstun:
		anim_sprite.modulate = Color(1, 1, 1)


func die() -> void:
	enemy_health = 0
	set_process(false)
	enemy_died.emit()
	anim_sprite.play("KO")
	await anim_sprite.animation_finished
	queue_free()


func _on_player_died() -> void:
	set_process(false)
	is_attacking = false
	is_walking = false
	combo_path = ""
	anim_sprite.play("WIN")


# =====================================================================
# Z DE RYUGAN
# =====================================================================

func _on_player_z_started() -> void:
	ai_disabled = true
	combo_path = ""
	combo_step = 0


func _on_player_z_ended() -> void:
	ai_disabled = false
	think_timer = 0.0
	player_was_attacking = false
	# Si el Z no llego a pegar, sale de la pose de golpe
	if not enemy_is_hitstun and not is_walking and not is_attacking and enemy_health > 0:
		anim_sprite.play("Idle")


func _log(message: String) -> void:
	if show_debug:
		print("Cazarrecompensas - ", message)
