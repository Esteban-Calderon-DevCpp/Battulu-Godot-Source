extends CharacterBody2D

# =====================================================================
# LADRON - Enemigo controlado por IA
#
# Ataques:
#   Combo A    Tecla_A, AA, AAD
#   Combo D    Tecla_D, DD
#   Especial   Tecla_Z
#
# Mientras Ryugan hace su Z, la IA se apaga pero Ladron puede recibir dano.
# =====================================================================

signal enemy_died

@onready var anim_sprite: AnimatedSprite2D = $AnimatedSprite2D
@onready var anim_player: AnimationPlayer = $AnimationPlayer
@onready var hurtbox: Node2D = $Hurtbox
@onready var knife_slash_sound = $KnifeSlashSound
@onready var knife_throw_sound = $KnifeThrowSound

# --- Ajustes visibles en el Inspector ---
@export_group("Ajustable - Dificultad de Ladron")
## Velocidad de animacion. 1.0 es normal.
@export_range(0.5, 1.5, 0.01) var speed_multiplier: float = 1.0
## Sube ataques y baja tiempos de espera y errores. 1.0 es neutral.
@export_range(0.3, 1.7, 0.01) var aggression_multiplier: float = 0.7
## Cuantos movimientos del jugador recuerda.
@export_range(1, 6, 1) var pattern_memory_size: int = 6
## Probabilidad de atacar al llegar a rango.
@export_range(0.3, 0.95, 0.01) var approach_instant_attack_chance: float = 0.75
## Probabilidad de encadenar otro combo al terminar uno.
@export_range(0.05, 0.6, 0.01) var combo_reengage_chance: float = 0.1
## Probabilidad de defenderse si el jugador ataca mucho.
@export_range(0.1, 0.9, 0.01) var defensive_trigger_chance: float = 0.35

# --- Constantes ---
const ATTACK_RANGE: float = 140.0
const SAFE_DISTANCE: float = 150.0
const TOO_CLOSE: float = 70.0
const MIN_DISTANCE_TO_PLAYER: float = 80.0
const LIMIT_LEFT: float = 100.0
const LIMIT_RIGHT: float = 1100.0
const INACTIVITY_THRESHOLD: float = 1.2  # Jugador quieto: Ladron va a buscarlo

# Cuanto cambia cada valor segun el marcador
const ADAPTIVE_ATTACK_SWING: float = 0.35
const ADAPTIVE_DECISION_SWING: float = 0.10
const ADAPTIVE_COOLDOWN_SWING: float = 0.25
const ADAPTIVE_MISTAKE_SWING: float = 0.12
const ADAPTIVE_REACTION_SWING: float = 0.08

const ATTACK_DAMAGE: Dictionary = {
	"Tecla_A": 10, "Tecla_D": 15, "Tecla_Z": 45,
	"AA": 18, "AAD": 28, "DD": 22,
}
const DEFAULT_DAMAGE: int = 10

const COMBOS: Dictionary = {
	"A": ["Tecla_A", "AA", "AAD"],
	"D": ["Tecla_D", "DD"],
}

# --- Estado de combate ---
var enemy_health: int = 350
var enemy_max_health: int = 350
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
var movement_completed: bool = true
var start_hurtbox_x: float = 0.0
var start_character_x: float = 0.0
var anim_player_finished: bool = false
var anim_sprite_finished: bool = false

# Velocidades base, se escalan con speed_multiplier
var original_speed_scale: float = 2.4
var walk_speed_scale: float = 3.8
var attack_speed_scale_light: float = 3.4
var attack_speed_scale_special: float = 3.0
var attack_speed_scale_combo: float = 3.6

# --- Estado de la IA ---
enum AIState { IDLE, APPROACH, RETREAT, ATTACK, COMBO, DEFENSIVE, COUNTER, COOLDOWN }
var current_state: AIState = AIState.IDLE

var decision_timer: float = 0.0
var cooldown_timer: float = 0.0
var state_change_cooldown: float = 0.0
var min_state_duration: float = 0.2

# Valores neutrales (base_) y valores en uso
var base_decision_delay: float = 0.18
var base_cooldown_duration: float = 0.5
var base_attack_probability: float = 0.5
var base_mistake_probability: float = 0.18
var base_reaction_delay: float = 0.15
var decision_delay: float = 0.18
var cooldown_duration: float = 0.5
var attack_probability: float = 0.5
var mistake_probability: float = 0.18
var reaction_delay: float = 0.15

var combo_probability: float = 0.35
var special_attack_probability: float = 0.12
var counter_probability: float = 0.20
var comeback_factor: float = 0.0  # Positivo: va ganando el jugador

var combo_active: bool = false
var combo_path: String = ""
var combo_chain_step: int = 0

var defensive_mode: bool = false
var defensive_timer: float = 0.0
var defensive_duration: float = 1.0

# Lectura del jugador
var player_pattern: Array = []
var max_pattern_memory: int = 3
var player_aggressive_count: int = 0
var player_defensive_count: int = 0
var player_inactivity_timer: float = 0.0
var last_player_position: Vector2 = Vector2.ZERO


# =====================================================================
# INICIO Y BUCLE PRINCIPAL
# =====================================================================

func _ready() -> void:
	add_to_group("enemy")
	apply_difficulty_settings()

	_set_speed(original_speed_scale)
	anim_sprite.animation_finished.connect(_on_anim_sprite_finished)
	anim_player.animation_finished.connect(_on_anim_player_finished)
	anim_sprite.play("Idle")

	# Espera un frame para que los demas nodos ya esten en sus grupos
	await get_tree().process_frame

	player = get_tree().get_first_node_in_group("player")
	if player:
		last_player_position = player.global_position
		connect_player_signals()
	else:
		push_warning("Ladron: no se encontro al jugador")

	barra_vida = get_tree().get_first_node_in_group("barra_vida_enemigo")
	if not barra_vida:
		push_warning("Ladron: no se encontro la barra de vida")


func apply_difficulty_settings() -> void:
	original_speed_scale *= speed_multiplier
	walk_speed_scale *= speed_multiplier
	attack_speed_scale_light *= speed_multiplier
	attack_speed_scale_special *= speed_multiplier
	attack_speed_scale_combo *= speed_multiplier

	# Mas agresividad: mas probabilidad de atacar
	base_attack_probability = clamp(base_attack_probability * aggression_multiplier, 0.05, 0.95)
	combo_probability = clamp(combo_probability * aggression_multiplier, 0.05, 0.95)
	special_attack_probability = clamp(special_attack_probability * aggression_multiplier, 0.02, 0.9)
	counter_probability = clamp(counter_probability * aggression_multiplier, 0.02, 0.9)

	# Mas agresividad: menos errores y menos espera
	base_mistake_probability = clamp(base_mistake_probability / aggression_multiplier, 0.02, 0.6)
	base_decision_delay = clamp(base_decision_delay / aggression_multiplier, 0.08, 0.5)
	base_cooldown_duration = clamp(base_cooldown_duration / aggression_multiplier, 0.25, 1.2)
	base_reaction_delay = clamp(base_reaction_delay / aggression_multiplier, 0.05, 0.4)

	max_pattern_memory = pattern_memory_size


func connect_player_signals() -> void:
	var signals: Dictionary = {
		"attack_performed": _on_player_attacked,
		"player_died": _on_player_died,
		"z_attack_started": _on_player_z_started,
		"z_attack_ended": _on_player_z_ended,
	}
	for signal_name in signals:
		if player.has_signal(signal_name):
			player.connect(signal_name, signals[signal_name])


func _process(delta: float) -> void:
	z_index = int(global_position.y)
	clamp_position()

	if ai_disabled or is_walking or is_attacking or enemy_is_hitstun or not player:
		return

	decision_timer -= delta
	cooldown_timer -= delta
	defensive_timer -= delta
	state_change_cooldown -= delta

	update_adaptive_difficulty()

	if defensive_timer <= 0:
		defensive_mode = false

	analyze_player_behavior()
	analyze_player_movement(delta)

	match current_state:
		AIState.IDLE:
			handle_idle_state()
		AIState.APPROACH:
			handle_approach_state()
		AIState.RETREAT:
			handle_retreat_state()
		AIState.COMBO:
			handle_combo_state()
		AIState.DEFENSIVE:
			handle_defensive_state()
		AIState.COUNTER:
			handle_counter_state()
		AIState.COOLDOWN:
			handle_cooldown_state()


# Si el jugador va ganando, Ladron se pone mas agresivo; si va perdiendo, afloja
func update_adaptive_difficulty() -> void:
	if not ("health" in player) or not ("max_health" in player):
		return

	var enemy_ratio: float = float(enemy_health) / float(enemy_max_health)
	var player_ratio: float = float(player.health) / float(player.max_health)
	var gap: float = clamp(player_ratio - enemy_ratio, -1.0, 1.0)

	# Cambio gradual
	comeback_factor = lerp(comeback_factor, gap, 0.05)

	attack_probability = clamp(base_attack_probability + comeback_factor * ADAPTIVE_ATTACK_SWING, 0.25, 0.85)
	mistake_probability = clamp(base_mistake_probability - comeback_factor * ADAPTIVE_MISTAKE_SWING, 0.04, 0.30)
	decision_delay = clamp(base_decision_delay - comeback_factor * ADAPTIVE_DECISION_SWING, 0.08, 0.28)
	reaction_delay = clamp(base_reaction_delay - comeback_factor * ADAPTIVE_REACTION_SWING, 0.05, 0.22)
	cooldown_duration = clamp(base_cooldown_duration - comeback_factor * ADAPTIVE_COOLDOWN_SWING, 0.25, 0.75)


# =====================================================================
# LECTURA DEL JUGADOR
# =====================================================================

# Solo actua si el jugador tiene un metodo is_attacking()
func analyze_player_behavior() -> void:
	if not (player.has_method("is_attacking") and player.is_attacking()):
		return

	player_inactivity_timer = 0.0
	record_player_action("attack")

	if randf() < counter_probability and not defensive_mode:
		if get_distance_to_player() <= ATTACK_RANGE:
			change_state(AIState.COUNTER)


func analyze_player_movement(delta: float) -> void:
	var player_pos: Vector2 = player.global_position
	var movement: float = player_pos.x - last_player_position.x

	if abs(movement) > 10.0:
		player_inactivity_timer = 0.0
		var towards_me: bool = sign(movement) == sign(global_position.x - player_pos.x)
		record_player_action("approach" if towards_me else "retreat")
	else:
		player_inactivity_timer += delta

	last_player_position = player_pos


func record_player_action(action: String) -> void:
	player_pattern.append(action)
	if player_pattern.size() > max_pattern_memory:
		player_pattern.pop_front()

	player_defensive_count = player_pattern.count("retreat")
	player_aggressive_count = player_pattern.size() - player_defensive_count


# True si 2 de los ultimos 3 movimientos fueron ataques
func player_is_likely_to_attack() -> bool:
	if player_pattern.size() < 3:
		return false
	return player_pattern.slice(-3).count("attack") >= 2


func get_distance_to_player() -> float:
	if not player:
		return 999999.0
	return abs(player.global_position.x - global_position.x)


# =====================================================================
# ESTADOS DE LA IA
# =====================================================================

func change_state(new_state: AIState) -> void:
	current_state = new_state
	decision_timer = reaction_delay
	state_change_cooldown = min_state_duration


func _start_defense() -> void:
	defensive_mode = true
	defensive_timer = defensive_duration


func handle_idle_state() -> void:
	if decision_timer > 0 or state_change_cooldown > 0:
		return

	var distance: float = get_distance_to_player()
	decision_timer = decision_delay

	if player_inactivity_timer >= INACTIVITY_THRESHOLD:
		change_state(AIState.COMBO if distance <= ATTACK_RANGE else AIState.APPROACH)
	elif distance >= TOO_CLOSE and distance <= ATTACK_RANGE and randf() < attack_probability:
		change_state(AIState.COMBO)
	elif player_is_likely_to_attack() and distance <= ATTACK_RANGE and randf() < 0.5:
		change_state(AIState.RETREAT)
	elif distance < TOO_CLOSE:
		change_state(AIState.RETREAT)
	elif player_aggressive_count >= 2 and randf() < defensive_trigger_chance:
		_start_defense()
		change_state(AIState.DEFENSIVE)
	else:
		change_state(AIState.APPROACH)


func handle_approach_state() -> void:
	if decision_timer > 0 or state_change_cooldown > 0:
		return

	var distance: float = get_distance_to_player()
	decision_timer = decision_delay * 0.5

	if distance <= ATTACK_RANGE:
		change_state(AIState.COMBO if randf() < approach_instant_attack_chance else AIState.RETREAT)
	elif movement_completed:
		movement_completed = false
		move_towards_player()


func handle_retreat_state() -> void:
	if decision_timer > 0 or state_change_cooldown > 0:
		return

	var distance: float = get_distance_to_player()
	decision_timer = decision_delay * 0.6

	if player_inactivity_timer >= INACTIVITY_THRESHOLD:
		change_state(AIState.APPROACH)
	elif distance >= SAFE_DISTANCE:
		change_state(AIState.IDLE)
	elif distance > ATTACK_RANGE and randf() < 0.25:
		change_state(AIState.APPROACH)
	elif movement_completed:
		movement_completed = false
		move_away_from_player()


func handle_combo_state() -> void:
	if not combo_active:
		if randf() < special_attack_probability:
			execute_attack("Tecla_Z")
			cooldown_timer = cooldown_duration * 1.5
			change_state(AIState.RETREAT)
			return

		combo_active = true
		combo_chain_step = 0
		combo_path = "A" if randf() < 0.5 else "D"

	perform_combo_attack()


func handle_defensive_state() -> void:
	var distance: float = get_distance_to_player()

	if player_inactivity_timer >= INACTIVITY_THRESHOLD:
		defensive_mode = false
		change_state(AIState.APPROACH)
	elif distance < TOO_CLOSE:
		if movement_completed:
			movement_completed = false
			move_away_from_player()
	elif distance > SAFE_DISTANCE:
		change_state(AIState.APPROACH)
	elif defensive_timer <= 0:
		change_state(AIState.IDLE)


func handle_counter_state() -> void:
	execute_attack("Tecla_Z" if randf() < 0.4 else "Tecla_D")
	cooldown_timer = cooldown_duration * 0.5
	change_state(AIState.RETREAT)


func handle_cooldown_state() -> void:
	if cooldown_timer > 0:
		return

	if combo_active:
		change_state(AIState.COMBO)
	elif randf() < mistake_probability:
		change_state(AIState.RETREAT)
	else:
		var distance: float = get_distance_to_player()
		if distance <= ATTACK_RANGE and randf() < attack_probability:
			change_state(AIState.COMBO)
		elif distance > ATTACK_RANGE and randf() < 0.5:
			change_state(AIState.APPROACH)
		else:
			change_state(AIState.IDLE)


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
	_walk("Camin_Adelante")


func walk_right() -> void:
	_walk("Camin_Atras")


func _walk(anim_name: String) -> void:
	is_walking = true
	anim_sprite_finished = false
	_save_start_positions()
	_set_speed(walk_speed_scale)

	anim_sprite.play(anim_name)
	if anim_player.has_animation(anim_name):
		anim_player.play(anim_name)


func perform_combo_attack() -> void:
	var chain: Array = COMBOS[combo_path]
	execute_attack(chain[combo_chain_step])
	combo_chain_step += 1

	if combo_chain_step >= chain.size():
		finish_combo()
	else:
		cooldown_timer = cooldown_duration * 0.3


func finish_combo() -> void:
	_reset_combo()

	if randf() < combo_reengage_chance:
		cooldown_timer = cooldown_duration * 0.4
		change_state(AIState.COOLDOWN)
	elif randf() < 0.85:
		change_state(AIState.RETREAT)
	else:
		_start_defense()
		change_state(AIState.DEFENSIVE)


func _reset_combo() -> void:
	combo_active = false
	combo_path = ""
	combo_chain_step = 0


func execute_attack(anim_name: String) -> void:
	is_attacking = true
	anim_player_finished = false
	anim_sprite_finished = false
	_save_start_positions()

	match anim_name:
		"Tecla_A", "Tecla_D":
			_set_speed(attack_speed_scale_light)
		"Tecla_Z":
			_set_speed(attack_speed_scale_special)
		_:
			_set_speed(attack_speed_scale_combo)

	anim_sprite.play(anim_name)
	if anim_player.has_animation(anim_name):
		anim_player.play(anim_name)
	else:
		anim_player_finished = true

	match anim_name:
		"Tecla_A":
			_play_delayed(knife_slash_sound, 0.5)
		"Tecla_D":
			_play_delayed(knife_slash_sound, 0.3)
		"Tecla_Z":
			_play_delayed(knife_throw_sound, 0.5)


func _play_delayed(sound: Node, delay: float) -> void:
	if sound:
		get_tree().create_timer(delay).timeout.connect(sound.play)


func _save_start_positions() -> void:
	start_character_x = position.x
	if hurtbox:
		start_hurtbox_x = hurtbox.position.x


func _set_speed(speed: float) -> void:
	anim_sprite.speed_scale = speed
	anim_player.speed_scale = speed


func clamp_position() -> void:
	position.x = clamp(position.x, LIMIT_LEFT, LIMIT_RIGHT)


# La llama el Hitbox para saber cuanto dano hacer
func get_attack_damage() -> int:
	var current: String = String(anim_sprite.animation) if anim_sprite else ""
	return ATTACK_DAMAGE.get(current, DEFAULT_DAMAGE)


# =====================================================================
# FIN DE ANIMACIONES
# =====================================================================

func _on_anim_sprite_finished() -> void:
	anim_sprite_finished = true
	finish_movement_or_attack()


func _on_anim_player_finished(_anim_name: String) -> void:
	if is_attacking:
		anim_player_finished = true
		finish_movement_or_attack()


func finish_movement_or_attack() -> void:
	if is_walking and anim_sprite_finished:
		complete_action()
	elif is_attacking and anim_sprite_finished and anim_player_finished:
		complete_action()


# El desplazamiento animado del Hurtbox se traslada al personaje
func complete_action() -> void:
	if is_walking:
		_set_speed(original_speed_scale)

	if hurtbox:
		var movement: float = hurtbox.position.x - start_hurtbox_x
		var new_x: float = start_character_x + movement

		# No encimarse con el jugador
		if player and player.has_node("Hurtbox"):
			if abs(new_x - player.position.x) < MIN_DISTANCE_TO_PLAYER:
				var side: float = -1.0 if movement > 0 else 1.0
				new_x = player.position.x + side * MIN_DISTANCE_TO_PLAYER

		position.x = new_x
		hurtbox.position.x = start_hurtbox_x
		start_character_x = new_x

	is_walking = false
	is_attacking = false
	anim_sprite_finished = false
	anim_player_finished = false
	movement_completed = true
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
	print("Ladron recibio ", damage, " de dano. HP: ", enemy_health, "/", enemy_max_health)

	if barra_vida:
		barra_vida.recibir_daño(damage)

	enemy_invulnerable = true
	enemy_is_hit = true
	enemy_is_hitstun = true
	_interrupt_action()

	change_state(AIState.COOLDOWN)
	cooldown_timer = cooldown_duration

	if randf() < 0.4 and not defensive_mode:
		_start_defense()
		change_state(AIState.RETREAT)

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
	# Regresa el Hurtbox a su sitio si el golpe corta un paso o un ataque
	if (is_walking or is_attacking) and hurtbox:
		hurtbox.position.x = start_hurtbox_x
	anim_player.stop()

	is_walking = false
	is_attacking = false
	anim_sprite_finished = false
	anim_player_finished = false
	movement_completed = true
	_reset_combo()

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
	anim_sprite.play("WIN")


# =====================================================================
# REACCIONES AL JUGADOR
# =====================================================================

# Requiere que el jugador emita la senal attack_performed
func _on_player_attacked() -> void:
	record_player_action("attack")
	if ai_disabled:
		return
	player_inactivity_timer = 0.0

	# Intenta esquivar
	if not is_attacking and not is_walking and not enemy_is_hitstun and randf() < 0.45:
		change_state(AIState.RETREAT)
		movement_completed = true


func _on_player_z_started() -> void:
	ai_disabled = true


func _on_player_z_ended() -> void:
	ai_disabled = false
	decision_timer = 0.0
	state_change_cooldown = 0.0
	# Si el Z no llego a pegar, sale de la pose de golpe
	if not enemy_is_hitstun and not is_walking and not is_attacking and enemy_health > 0:
		anim_sprite.play("Idle")
