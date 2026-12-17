extends CharacterBody2D

# =====================================================================
# BANDIDA - Enemiga explosiva
#
# Entra rapido, golpea, sale y vuelve a entrar. A veces amaga.
#
# Ataques:
#   A, AA   Combo de dos golpes
#   D       Golpe unico
#
# La separacion con Ryugan se calcula con las dos Hurtbox:
# nunca se enciman ni se atraviesan.
# =====================================================================

signal enemy_died

@onready var anim_sprite: AnimatedSprite2D = $AnimatedSprite2D
@onready var anim_player: AnimationPlayer = $AnimationPlayer
@onready var hurtbox: Node2D = $Hurtbox
@onready var punch_sound: AudioStreamPlayer = get_node_or_null("PunchSound")
@onready var fireball_sound: AudioStreamPlayer = get_node_or_null("Fireball")
@onready var vanish_attack_sound: AudioStreamPlayer = _find_audio(["Vanish", "vanish"])
@onready var vanish_walk_sound: AudioStreamPlayer = _find_audio(["vanish", "Vanish"])

# --- Ajustes visibles en el Inspector ---
@export_group("Dificultad")
## Velocidad de animacion. 1.0 es normal.
@export_range(0.5, 1.5, 0.01) var speed_multiplier: float = 1.0

@export_group("Personalidad")
## Velocidad extra al moverse.
@export_range(1.0, 2.0, 0.05) var dash_multiplier: float = 1.25
## Probabilidad de atacar de nuevo sin salir.
@export_range(0.0, 1.0, 0.05) var reengage_chance: float = 0.35
## Probabilidad de amagar: llega a rango y sale sin atacar.
@export_range(0.0, 1.0, 0.05) var feint_chance: float = 0.15
## Pasos maximos hacia atras despues de atacar.
@export_range(1, 5, 1) var max_retreat_steps: int = 3

@export_group("Separacion")
## Distancia minima entre los centros de las Hurtbox.
## Si las cajas son mas anchas, manda el ancho de las cajas.
@export_range(20.0, 200.0, 5.0) var min_separation: float = 80.0

# --- Constantes ---
const ATTACK_RANGE: float = 140.0
const LIMIT_LEFT: float = 100.0
const LIMIT_RIGHT: float = 1100.0
const DEFAULT_HALF_WIDTH: float = 40.0

const COMBOS: Dictionary = {
	"A": ["Tecla_A", "AA"],
	"D": ["Tecla_D"],
}
const ATTACK_DAMAGE: Dictionary = {"Tecla_A": 10, "Tecla_D": 15, "AA": 18}
const DEFAULT_DAMAGE: int = 10

# --- Estado de combate ---
var enemy_health: int = 500
var enemy_max_health: int = 500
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
var attack_speed_scale_combo: float = 3.6

# --- Estado de la IA ---
var think_timer: float = 0.0
var retreat_steps: int = 0
var combo_path: String = ""  # Vacio si no hay combo en curso
var combo_step: int = 0
var side: float = 1.0  # Lado del jugador que ocupa: 1 derecha, -1 izquierda


# =====================================================================
# INICIO Y BUCLE PRINCIPAL
# =====================================================================

func _ready() -> void:
	add_to_group("enemy")

	original_speed_scale *= speed_multiplier
	walk_speed_scale *= speed_multiplier * dash_multiplier
	attack_speed_scale_light *= speed_multiplier
	attack_speed_scale_combo *= speed_multiplier

	_set_speed(original_speed_scale)
	anim_sprite.animation_finished.connect(_on_anim_sprite_finished)
	anim_player.animation_finished.connect(_on_anim_player_finished)
	anim_sprite.play("Idle")

	# Una animacion en loop nunca termina y deja al personaje trabado
	for anim_name in ["Camin_Adelante", "Camin_Atras", "Tecla_A", "AA", "Tecla_D"]:
		if anim_sprite.sprite_frames.has_animation(anim_name):
			anim_sprite.sprite_frames.set_animation_loop(anim_name, false)

	# Espera un frame para que los demas nodos ya esten en sus grupos
	await get_tree().process_frame

	player = get_tree().get_first_node_in_group("player")
	if player:
		_connect_player_signals()
		side = 1.0 if global_position.x >= player.global_position.x else -1.0
	else:
		push_warning("Bandida: no se encontro al jugador")

	barra_vida = get_tree().get_first_node_in_group("barra_vida_enemigo")
	if not barra_vida:
		push_warning("Bandida: no se encontro la barra de vida")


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

	if not is_instance_valid(player):
		return

	# Durante el Z, el avance de Ryugan no debe empujarla
	if ai_disabled:
		return

	_keep_separation()
	think_timer -= delta

	if is_walking or is_attacking or enemy_is_hitstun:
		return

	if combo_path != "":
		_continue_combo()
	elif think_timer <= 0.0:
		_think()


# =====================================================================
# SEPARACION ENTRE HURTBOX
# =====================================================================

# Devuelve [centro_x, medio_ancho] de una Hurtbox en coordenadas globales
func _box_data(box: Node2D) -> Array:
	var left: float = INF
	var right: float = -INF
	for child in box.get_children():
		if child is CollisionShape2D and child.shape and not child.disabled:
			var half: float = child.shape.get_rect().size.x * abs(child.global_scale.x) / 2.0
			left = min(left, child.global_position.x - half)
			right = max(right, child.global_position.x + half)

	if left > right:
		return [box.global_position.x, DEFAULT_HALF_WIDTH]
	return [(left + right) / 2.0, (right - left) / 2.0]


func _player_box() -> Array:
	var box: Node = player.get_node_or_null("Hurtbox")
	if box:
		return _box_data(box)
	return [player.global_position.x, DEFAULT_HALF_WIDTH]


func _required_distance() -> float:
	return max(min_separation, _box_data(hurtbox)[1] + _player_box()[1])


# Distancia entre centros. Negativa si cruzo al otro lado
func _signed_distance() -> float:
	return (_box_data(hurtbox)[0] - _player_box()[0]) * side


# Si las cajas se enciman, retrocede lo que falte
func _keep_separation() -> void:
	var distance: float = _signed_distance()
	var required: float = _required_distance()

	# Quedo por completo al otro lado: se acepta el nuevo lado
	if distance < -required * 2.0:
		side = -side
		return

	if distance >= required:
		return

	var push: float = (required - distance) * side
	position.x += push
	start_character_x += push
	clamp_position()


func get_distance_to_player() -> float:
	if not is_instance_valid(player):
		return 999999.0
	return abs(_signed_distance())


func _attack_reach() -> float:
	return max(ATTACK_RANGE, _required_distance() + 40.0)


func _is_cornered() -> bool:
	if side > 0.0:
		return position.x >= LIMIT_RIGHT - 10.0
	return position.x <= LIMIT_LEFT + 10.0


# =====================================================================
# DECISIONES
# =====================================================================

func _think() -> void:
	if retreat_steps > 0 and not _is_cornered():
		retreat_steps -= 1
		move_away_from_player()
		return
	retreat_steps = 0

	if get_distance_to_player() > _attack_reach():
		move_towards_player()
	elif randf() < feint_chance and not _is_cornered():
		retreat_steps = randi_range(1, 2)
	else:
		_start_combo("A" if randf() < 0.5 else "D")


func _start_combo(path: String) -> void:
	combo_path = path
	combo_step = 0
	_continue_combo()


func _continue_combo() -> void:
	var chain: Array = COMBOS[combo_path]

	if not execute_attack(chain[combo_step]):
		_end_combo()
		return

	combo_step += 1
	if combo_step >= chain.size():
		_end_combo()


# Despues de atacar: repite o sale
func _end_combo() -> void:
	combo_path = ""
	combo_step = 0
	think_timer = randf_range(0.03, 0.12)

	# Si va perdiendo, insiste mas
	if randf() >= reengage_chance + max(_health_gap(), 0.0) * 0.3:
		retreat_steps = randi_range(1, max_retreat_steps)


# Positivo si el jugador va ganando
func _health_gap() -> float:
	if not is_instance_valid(player) or not ("health" in player and "max_health" in player):
		return 0.0
	var player_ratio: float = float(player.health) / float(player.max_health)
	return clamp(player_ratio - float(enemy_health) / float(enemy_max_health), -1.0, 1.0)


# =====================================================================
# ATAQUES
# =====================================================================

func execute_attack(anim_name: String) -> bool:
	if not anim_sprite.sprite_frames.has_animation(anim_name):
		push_warning("Bandida: falta la animacion '%s'" % anim_name)
		return false

	is_attacking = true
	_save_start_positions()
	_set_speed(attack_speed_scale_combo if anim_name == "AA" else attack_speed_scale_light)

	anim_sprite.play(anim_name)
	if anim_player.has_animation(anim_name):
		anim_player.play(anim_name)
	else:
		anim_player_finished = true

	match anim_name:
		"Tecla_A":
			_play_sound(punch_sound, 0.5)
		"Tecla_D":
			_play_sound(fireball_sound, 0.3)
		"AA":
			_play_sound(vanish_attack_sound, 0.0)
	return true


# La llama el Hitbox para saber cuanto dano hacer
func get_attack_damage() -> int:
	var current: String = String(anim_sprite.animation)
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
	# No avanza si las cajas ya se tocan
	if direction == -side and get_distance_to_player() <= _required_distance() + 2.0:
		think_timer = 0.05
		return

	is_walking = true
	_save_start_positions()
	_set_speed(walk_speed_scale)

	anim_sprite.play(anim_name)
	if anim_player.has_animation(anim_name):
		anim_player.play(anim_name)
	_play_sound(vanish_walk_sound, 0.0)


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
		position.x = new_x
		hurtbox.position.x = start_hurtbox_x
		if is_instance_valid(player):
			_keep_separation()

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
	print("Bandida recibio ", damage, " de dano. HP: ", enemy_health, "/", enemy_max_health)

	if barra_vida:
		barra_vida.recibir_daño(damage)

	enemy_invulnerable = true
	enemy_is_hit = true
	enemy_is_hitstun = true
	_interrupt_action()

	# Sale de un salto despues del golpe
	retreat_steps = randi_range(1, 2)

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
	# Si el Z no llego a pegar, sale de la pose de golpe
	if not enemy_is_hitstun and not is_walking and not is_attacking and enemy_health > 0:
		anim_sprite.play("Idle")


func _find_audio(names: Array) -> AudioStreamPlayer:
	for node_name in names:
		var node: Node = get_node_or_null(node_name)
		if node is AudioStreamPlayer:
			return node
	return null
