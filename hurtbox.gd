extends Area2D

# =====================================================================
# HURTBOX - Zona que recibe golpes
#
# Va en el nodo Hurtbox (Area2D).
#
# Solo detecta las Hitbox enemigas. El dano lo maneja el personaje
# padre con su funcion take_damage().
# =====================================================================

@export_group("Depuracion")
## Muestra en consola los golpes detectados.
@export var show_debug: bool = false


# =====================================================================
# INICIO
# =====================================================================

func _ready() -> void:
	area_entered.connect(_on_area_entered)

	# Siempre activa para recibir golpes
	monitoring = true

	_log("Configurada")


# =====================================================================
# DETECCION DE GOLPES
# =====================================================================

func _on_area_entered(area: Area2D) -> void:
	# Solo cuentan las Hitbox
	if area.name != "Hitbox":
		return

	# No recibe golpes de si mismo
	if area.get_parent() == get_parent():
		return

	_log("Golpe recibido de " + String(area.get_parent().name))


# =====================================================================
# UTILIDADES
# =====================================================================

func _log(message: String) -> void:
	if show_debug:
		print("Hurtbox de ", get_parent().name, " - ", message)
