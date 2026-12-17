extends Area2D

# =====================================================================
# HITBOX - Zona que golpea
#
# Va en el nodo Hitbox (Area2D).
#
# Detecta las Hurtbox enemigas y les aplica dano con take_damage().
# El AnimationPlayer la activa y desactiva.
#
# Dano: usa get_attack_damage() del atacante. Si no existe,
# usa el dano base.
# =====================================================================

@export_group("Dano")
## Dano base.
@export var damage: int = 10

@export_group("Depuracion")
## Muestra en consola los golpes conectados.
@export var show_debug: bool = false


# =====================================================================
# INICIO
# =====================================================================

func _ready() -> void:
	area_entered.connect(_on_area_entered)

	# Empieza apagada
	monitoring = false

	_log("Configurada")


# =====================================================================
# GOLPES
# =====================================================================

func _on_area_entered(area: Area2D) -> void:
	# Solo cuentan las Hurtbox
	if area.name != "Hurtbox":
		return

	# No se golpea a si mismo
	var target: Node = area.get_parent()
	if target == get_parent():
		return

	if not target.has_method("take_damage"):
		push_warning("Hitbox: '%s' no tiene take_damage()" % target.name)
		return

	_log("Golpe a " + String(target.name))
	target.take_damage(_get_damage())


func _get_damage() -> int:
	var attacker: Node = get_parent()
	if attacker.has_method("get_attack_damage"):
		return attacker.get_attack_damage()
	return damage


# =====================================================================
# ACTIVACION MANUAL
# =====================================================================

func enable() -> void:
	monitoring = true


func disable() -> void:
	monitoring = false


# =====================================================================
# UTILIDADES
# =====================================================================

func _log(message: String) -> void:
	if show_debug:
		print("Hitbox de ", get_parent().name, " - ", message)
