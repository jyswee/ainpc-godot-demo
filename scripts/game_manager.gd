extends Node

var client: Node
var npc_registry: Dictionary = {}  # server_id -> npc_node
var current_npc: Node = null
var is_connected := false

var _connection_checked := false
var _existing_npcs: Dictionary = {}  # name -> server id, NPCs created on an earlier run

signal npc_response_received(npc_node: Node, result: Dictionary)
signal connection_status_changed(connected: bool)

func _ready() -> void:
	client = preload("res://addons/ainpcengine/ainpcengine.gd").new()
	add_child(client)
	client.setup(Config.API_URL, Config.API_KEY, Config.GAME_ID)
	_check_connection()

func _check_connection() -> void:
	var health = await client.health()
	is_connected = health.get("status", "") in ["ok", "healthy"]
	if is_connected:
		# NPCs from an earlier run are reused: they keep their memory of the
		# player, and the game stays within the plan's NPC count.
		var listed = await client.list_npcs()
		if listed is Array:
			for npc in listed:
				_existing_npcs[npc.get("name", "")] = npc.get("id", "")
			print("[AINPCEngine] Connected to API")
		else:
			is_connected = false
			print("[AINPCEngine] The API refused the key in scripts/config.gd: %s" % listed.get("error", ""))
	else:
		print("[AINPCEngine] API unreachable — NPCs will appear but cannot respond")
	_connection_checked = true
	connection_status_changed.emit(is_connected)

func register_npc(npc_node: Node) -> void:
	# NPC nodes register from _ready, before the connection check has answered.
	if not _connection_checked:
		await connection_status_changed
	if not is_connected:
		print("[AINPCEngine] Offline — skipping NPC registration for %s" % npc_node.npc_name)
		return

	var personality = npc_node.get_personality()
	var server_id: String = _existing_npcs.get(personality["name"], "")
	if server_id.is_empty():
		var request = AINPCModels.create_npc_request(
			personality["name"],
			personality["role"],
			personality["traits"],
			personality["speechStyle"],
			personality["backstory"],
			personality["values"],
			personality["quirks"],
			personality["faction"],
			personality["location"],
			personality.get("inventory", [])
		)
		var result = await client.create_npc(request)
		if AINPCEngineClient.is_error(result):
			print("[AINPCEngine] Could not create %s: %s" % [npc_node.npc_name, result["error"]])
			return
		server_id = result["id"]
	npc_node.server_npc_id = server_id
	npc_registry[server_id] = npc_node
	print("[AINPCEngine] Registered NPC: %s -> %s" % [npc_node.npc_name, server_id])

# What the dialogue panel shows for a turn: the NPC's answer, or why there is none.
func _answer(npc_node: Node, result: Dictionary) -> Dictionary:
	if AINPCEngineClient.is_error(result):
		return {"response": {"dialogue": "* %s *" % result["error"], "emotion": "neutral"}}
	if result.has("response"):
		npc_response_received.emit(npc_node, result)
	return result

func approach_npc(npc_node: Node) -> Dictionary:
	if not is_connected or npc_node.server_npc_id.is_empty():
		return {"response": {"dialogue": "* The NPC stares blankly — no API connection *", "emotion": "neutral"}}
	var ctx = _build_context(npc_node)
	return _answer(npc_node, await client.approach(npc_node.server_npc_id, "player_1", ctx))

func say_to_npc(npc_node: Node, message: String) -> Dictionary:
	if not is_connected or npc_node.server_npc_id.is_empty():
		return {"response": {"dialogue": "* No API connection *", "emotion": "neutral"}}
	var ctx = _build_context(npc_node)
	return _answer(npc_node, await client.say(npc_node.server_npc_id, "player_1", message, ctx))

func request_trade(npc_node: Node, message: String) -> Dictionary:
	if not is_connected or npc_node.server_npc_id.is_empty():
		return {}
	var ctx = _build_context(npc_node)
	return _answer(npc_node, await client.request_trade(npc_node.server_npc_id, "player_1", message, ctx))

func accept_quest(npc_node: Node) -> Dictionary:
	if not is_connected or npc_node.server_npc_id.is_empty():
		return {}
	var ctx = _build_context(npc_node)
	return _answer(npc_node, await client.quest_accepted(npc_node.server_npc_id, "player_1", "I accept your quest", ctx))

func leave_npc(npc_node: Node) -> void:
	if not is_connected or npc_node.server_npc_id.is_empty():
		return
	var ctx = _build_context(npc_node)
	await client.player_left(npc_node.server_npc_id, "player_1", ctx)

func _build_context(npc_node: Node) -> Dictionary:
	var nearby: Array = []
	for id in npc_registry:
		if npc_registry[id] != npc_node:
			nearby.append(npc_registry[id].npc_name)

	var hour = Time.get_time_dict_from_system()["hour"]
	var time_of_day := "night"
	if hour >= 6 and hour < 12:
		time_of_day = "morning"
	elif hour >= 12 and hour < 17:
		time_of_day = "afternoon"
	elif hour >= 17 and hour < 21:
		time_of_day = "evening"

	return AINPCModels.game_context(
		npc_node.npc_location,
		time_of_day,
		"sunny",
		nearby,
		50,
		1,
		[],
		[]
	)
