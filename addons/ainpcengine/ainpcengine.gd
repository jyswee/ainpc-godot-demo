class_name AINPCEngineClient
extends Node

## AI NPC Engine REST client for Godot 4.
## Add as autoload or instance in your scene tree.
##
## Usage:
##   var client = AINPCEngineClient.new()
##   client.setup("https://ainpcengine.com", "your-key", "my-game")
##   add_child(client)
##   var result = await client.say(npc_id, "player1", "Hello!", context)
##
## Error shape:
##   A failed request returns { "error": String, "status": int, "code": String }
##   plus, when the server provides them, "payment_url", "upgrade_url",
##   "retry_after" (seconds), "field", "plan" and "limit". Check any result with
##   AINPCEngineClient.is_error(result). [signal request_failed] fires as well.
##
##   Codes: payment_required (402), npc_limit (402), feature_not_in_plan (402),
##   interaction_cap (429), event_rate (429: wait retry_after seconds),
##   invalid_field (400: see field), experts_failed / no_experts (503: the NPC
##   could not answer this turn, safe to retry), voice_unavailable (403),
##   network_error (status 0: no response from the server).
##   Requests that fail are not counted as interactions.
##
##   A 402 with code == "payment_required" means the account has no active
##   subscription (signup not finished, or subscription cancelled). There is no
##   free trial: every account is on a paid plan and the first month is paid at
##   signup. Send the developer to payment_url to finish signing up or
##   resubscribe. The [signal payment_required] signal fires in that case too.

const SDK_VERSION := "1.5.0"

## Emitted when the API returns 402 payment_required (no active subscription).
## Finish signing up or resubscribe at payment_url.
signal payment_required(payment_url: String, message: String)
## Emitted for every failed request, with the error Dictionary described above.
signal request_failed(error: Dictionary)

var base_url: String
var api_key: String
var game_id: String

func setup(p_base_url: String, p_api_key: String, p_game_id: String) -> void:
	base_url = p_base_url.rstrip("/")
	api_key = p_api_key
	game_id = p_game_id

## True when a result returned by this client is an error Dictionary.
static func is_error(result: Variant) -> bool:
	return result is Dictionary and result.has("error") and result.has("status")

# ── NPC CRUD ──────────────────────────────────────────────────────────

func create_npc(request: Dictionary) -> Dictionary:
	return await _api_post("/api/npcs", request)

func get_npc(npc_id: String) -> Dictionary:
	return await _api_get("/api/npcs/%s" % npc_id.uri_encode())

## Returns the game's NPCs as an Array, or an error Dictionary.
func list_npcs() -> Variant:
	return await _api_get("/api/npcs")

## Change name, role, faction, location, mood, inventory, personality or persona.
func update_npc(npc_id: String, updates: Dictionary) -> Dictionary:
	return await _api_patch("/api/npcs/%s" % npc_id.uri_encode(), updates)

## Returns true when the NPC was deleted.
func delete_npc(npc_id: String) -> bool:
	return not is_error(await _api_delete("/api/npcs/%s" % npc_id.uri_encode()))

# ── NPC Memory ────────────────────────────────────────────────────────

## Reset what one NPC remembers. See [method reset_memory].
func reset_npc_memory(npc_id: String) -> Dictionary:
	return await _reset_memory([npc_id], "")

## Reset what every NPC of the game remembers. See [method reset_memory].
func reset_all_memory(forgotten_at: String = "") -> Dictionary:
	return await _reset_memory(null, forgotten_at)

## Reset what these NPCs remember. They forget every player, every turn so far,
## and their mood and state; they keep who they are (name, persona, schedule,
## psychology, beliefs, knowledge). Cannot be undone. Not counted as interactions.
##
## A large reset takes several requests; this sends them and returns when it is
## finished: { "forgottenAt": String, "npcs": int, "erased": { "relationships":
## int, "states": int, "moods": int }, "remaining": Array, "unknown": Array,
## "done": bool }, or an error Dictionary. "unknown" lists ids that are not NPCs
## of this game. If "done" is false the reset stopped making progress: call
## again with the ids in "remaining" and its "forgottenAt" to finish it from
## the same moment.
func reset_memory(npc_ids: Array, forgotten_at: String = "") -> Dictionary:
	return await _reset_memory(npc_ids, forgotten_at)

func _reset_memory(npc_ids: Variant, forgotten_at: String) -> Dictionary:
	var total := {"forgottenAt": forgotten_at, "npcs": 0, "erased": {"relationships": 0, "states": 0, "moods": 0}, "remaining": [], "unknown": [], "done": true}
	var batches: Array = [null]
	if npc_ids != null:
		var seen := {}
		for id in npc_ids:
			seen[id] = true
		var ids: Array = seen.keys()
		# One request may name up to 2,000 NPCs; smaller batches answer sooner.
		batches = [ids] if ids.is_empty() else []
		for i in range(0, ids.size(), 500):
			batches.append(ids.slice(i, i + 500))
	for b in batches.size():
		var left = batches[b]
		var before := -1
		var stuck := 0
		var cleared := 0
		while true:
			var body := {"all": true} if left == null else {"npcIds": left}
			if total.forgottenAt != "":
				body["forgottenAt"] = total.forgottenAt
			var d = await _api_post("/api/npcs/memory/purge", body)
			if is_error(d):
				return d
			if total.forgottenAt == "":
				total.forgottenAt = d.forgottenAt
			total.unknown.append_array(d.unknown)
			for k in total.erased:
				total.erased[k] += int(d.erased[k])
			# A repeat for the whole game walks it again, so its count replaces the last one.
			cleared = int(d.npcs) if left == null else cleared + int(d.npcs)
			if d.done:
				break
			var still: Array = d.remaining
			stuck = 0 if before < 0 or still.size() < before else stuck + 1
			before = still.size()
			if stuck >= 3:
				total.npcs += cleared
				total.remaining = still.duplicate()
				for later in batches.slice(b + 1):
					total.remaining.append_array(later)
				total.done = false
				return total
			if left != null:
				left = still
		total.npcs += cleared
	return total

## What an NPC remembers, read without a turn (a turn would change it):
## { "npcId": String, "players": [ { "playerId", "trust", "standing", "metAt",
## "lastInteraction", "interactions", "debts", "recentEvents", "notes" } ] }.
## Give player_id for one player ("players" is then empty if the NPC remembers
## nothing of them). Not counted as an interaction.
func get_npc_memory(npc_id: String, player_id: String = "") -> Dictionary:
	var q := "" if player_id == "" else "?playerId=%s" % player_id.uri_encode()
	return await _api_get("/api/npcs/%s/memory%s" % [npc_id.uri_encode(), q])

## One NPC forgets one player (what it thought of them and every exchange with
## them) and keeps everything else. It remembers the player again from their
## next turn. Cannot be undone. Returns { "npcId", "playerId", "forgottenAt",
## "erased": { "relationships": int }, "done": true }, or an error Dictionary.
func forget_player(npc_id: String, player_id: String) -> Dictionary:
	return await _api_delete("/api/npcs/%s/memory?playerId=%s" % [npc_id.uri_encode(), player_id.uri_encode()])

# ── World facts ───────────────────────────────────────────────────────

## The game's world facts: { "facts": [ { "key", "value" } ], "max": int }.
## Every NPC of the game is given every fact on every turn.
func get_world_facts() -> Dictionary:
	return await _api_get("/api/world/facts")

## Set or change a world fact (up to 10 per game, 300 characters each; a key is
## up to 64 letters, digits, _ - or .). A new fact on a full game returns an
## error Dictionary with code "world_facts_full".
func set_world_fact(key: String, value: String) -> Dictionary:
	return await _send(HTTPClient.METHOD_PUT, "/api/world/facts/%s" % key.uri_encode(), {"value": value})

## Remove a world fact (code "fact_not_found" if there is none).
func remove_world_fact(key: String) -> Dictionary:
	return await _api_delete("/api/world/facts/%s" % key.uri_encode())

## Roles an NPC can have: an Array of Strings, or an error Dictionary.
func get_roles() -> Variant:
	var result = await _api_get("/api/npc-roles")
	if is_error(result):
		return result
	return result.get("roles", [])

## What your plan lets you edit: { "profile": bool, "personality": bool, "schedule": bool, ... }.
func get_editable_sections() -> Dictionary:
	return await _api_get("/api/npcs-editable")

# ── The NPC's mind ────────────────────────────────────────────────────

## Schedule, psychology, beliefs and knowledge of an NPC.
func get_mind(npc_id: String) -> Dictionary:
	return await _api_get("/api/npcs/%s/mind" % npc_id.uri_encode())

## Replace one section of the mind: "schedule" or "psychology" (a Dictionary),
## "beliefs" or "knowledge" (an Array). A save replaces the whole section, so
## read it, change it and send it back. Returns { section: saved value }.
## A section outside your plan returns code "feature_not_in_plan".
func save_mind_section(npc_id: String, section: String, value: Variant) -> Dictionary:
	return await _send(HTTPClient.METHOD_PUT, "/api/npcs/%s/mind/%s" % [npc_id.uri_encode(), section.uri_encode()], value)

func save_schedule(npc_id: String, schedule: Dictionary) -> Dictionary:
	return await save_mind_section(npc_id, "schedule", schedule)

func save_psychology(npc_id: String, psychology: Dictionary) -> Dictionary:
	return await save_mind_section(npc_id, "psychology", psychology)

func save_beliefs(npc_id: String, beliefs: Array) -> Dictionary:
	return await save_mind_section(npc_id, "beliefs", beliefs)

func save_knowledge(npc_id: String, knowledge: Array) -> Dictionary:
	return await save_mind_section(npc_id, "knowledge", knowledge)

# ── Events ────────────────────────────────────────────────────────────

func send_event(npc_id: String, event: Dictionary) -> Dictionary:
	return await _api_post("/api/npcs/%s/event" % npc_id.uri_encode(), event)

## Several events in one request: [{ "npcId": String, "event": Dictionary }, ...].
## A batch where only some events fail still succeeds: check "error" on each
## result. Only served events count as interactions.
func send_batch_events(events: Array) -> Dictionary:
	return await _api_post("/api/events", {"events": events})

# ── Convenience Event Wrappers ────────────────────────────────────────

func say(npc_id: String, player_id: String, message: String, context: Dictionary) -> Dictionary:
	return await send_event(npc_id, {
		"type": "player_dialogue",
		"playerId": player_id,
		"message": message,
		"context": context
	})

func approach(npc_id: String, player_id: String, context: Dictionary) -> Dictionary:
	return await send_event(npc_id, {
		"type": "player_approached",
		"playerId": player_id,
		"context": context
	})

func request_trade(npc_id: String, player_id: String, message: String, context: Dictionary) -> Dictionary:
	return await send_event(npc_id, {
		"type": "trade_requested",
		"playerId": player_id,
		"message": message,
		"context": context
	})

func start_combat(npc_id: String, player_id: String, context: Dictionary) -> Dictionary:
	return await send_event(npc_id, {
		"type": "combat_started",
		"playerId": player_id,
		"context": context
	})

func combat_ended(npc_id: String, player_id: String, context: Dictionary) -> Dictionary:
	return await send_event(npc_id, {
		"type": "combat_ended",
		"playerId": player_id,
		"context": context
	})

func quest_accepted(npc_id: String, player_id: String, message: String, context: Dictionary) -> Dictionary:
	return await send_event(npc_id, {
		"type": "quest_accepted",
		"playerId": player_id,
		"message": message,
		"context": context
	})

func quest_completed(npc_id: String, player_id: String, message: String, context: Dictionary) -> Dictionary:
	return await send_event(npc_id, {
		"type": "quest_completed",
		"playerId": player_id,
		"message": message,
		"context": context
	})

func quest_failed(npc_id: String, player_id: String, message: String, context: Dictionary) -> Dictionary:
	return await send_event(npc_id, {
		"type": "quest_failed",
		"playerId": player_id,
		"message": message,
		"context": context
	})

func player_left(npc_id: String, player_id: String, context: Dictionary) -> Dictionary:
	return await send_event(npc_id, {
		"type": "player_left",
		"playerId": player_id,
		"context": context
	})

func ambient_trigger(npc_id: String, context: Dictionary) -> Dictionary:
	return await send_event(npc_id, {
		"type": "ambient_trigger",
		"context": context
	})

func world_event(npc_id: String, message: String, context: Dictionary) -> Dictionary:
	return await send_event(npc_id, {
		"type": "world_event",
		"message": message,
		"context": context
	})

func npc_interaction(npc_id: String, other_npc_id: String, message: String, context: Dictionary) -> Dictionary:
	return await send_event(npc_id, {
		"type": "npc_interaction",
		"playerId": other_npc_id,
		"message": message,
		"context": context
	})

# ── Voice (TTS) ───────────────────────────────────────────────────────

## Generate spoken audio for NPC dialogue.
## Returns { "audio": String (base64), "format": String, "voice": String,
## "provider": String, "npcId": String, "npcName": String, "textLength": int }
## or an error Dictionary (see error shape above).
## Voice is not currently offered; this returns 403 `voice_unavailable`.
func speak(npc_id: String, text: String) -> Dictionary:
	return await _api_post("/api/npcs/%s/speak" % npc_id.uri_encode(), {"text": text})

# ── Generation ────────────────────────────────────────────────────────

func generate_npc(role: String = "", npc_name: String = "") -> Dictionary:
	var body := {}
	if role != "":
		body["role"] = role
	if npc_name != "":
		body["name"] = npc_name
	return await _api_post("/api/npcs/generate", body)

## Generate a fresh persona, schedule and psychology for an existing NPC.
## Its id, name and memory are kept; its personality is replaced.
func regenerate_persona(npc_id: String, role: String = "") -> Dictionary:
	var body := {"npcId": npc_id}
	if role != "":
		body["role"] = role
	return await _api_post("/api/npcs/generate", body)

func generate_batch(count: int = 5, role: String = "") -> Dictionary:
	var body := {"count": count}
	if role != "":
		body["role"] = role
	return await _api_post("/api/npcs/generate-batch", body)

# ── Stats / Health ────────────────────────────────────────────────────

func get_stats() -> Dictionary:
	return await _api_get("/api/stats")

## Public endpoint — no API key required.
func health() -> Dictionary:
	return await _api_get("/api/health", false)

# ── HTTP Helpers ──────────────────────────────────────────────────────

func _api_get(path: String, with_auth: bool = true) -> Variant:
	return await _send(HTTPClient.METHOD_GET, path, null, with_auth)

func _api_post(path: String, body: Dictionary) -> Variant:
	return await _send(HTTPClient.METHOD_POST, path, body)

func _api_patch(path: String, body: Dictionary) -> Variant:
	return await _send(HTTPClient.METHOD_PATCH, path, body)

func _api_delete(path: String) -> Variant:
	return await _send(HTTPClient.METHOD_DELETE, path)

func _send(method: HTTPClient.Method, path: String, body: Variant = null, with_auth: bool = true) -> Variant:
	var http := HTTPRequest.new()
	add_child(http)
	var payload := "" if body == null else JSON.stringify(body)
	var err := http.request(base_url + path, _headers(with_auth), method, payload)
	if err != OK:
		http.queue_free()
		return _fail({"error": "The request could not be sent (error %d)" % err, "status": 0, "code": "network_error"})
	var result = await http.request_completed
	http.queue_free()
	return _parse_response(result)

func _headers(with_auth: bool = true) -> PackedStringArray:
	var headers := PackedStringArray(["Content-Type: application/json"])
	if with_auth:
		headers.append("x-api-key: %s" % api_key)
		headers.append("x-game-id: %s" % game_id)
	return headers

func _parse_response(result: Array) -> Variant:
	var response_code: int = result[1]
	if result[0] != HTTPRequest.RESULT_SUCCESS or response_code == 0:
		return _fail({"error": "No response from the server", "status": 0, "code": "network_error"})
	var body: PackedByteArray = result[3]
	var text := body.get_string_from_utf8()
	var parsed = null
	if text != "":
		parsed = JSON.parse_string(text)
		if parsed == null and response_code < 400:
			return _fail({"error": "Failed to parse response", "status": response_code, "code": "bad_response"})
	if response_code >= 400:
		return _fail(_error_from(response_code, parsed))
	if parsed == null:
		return {}
	return parsed

func _error_from(response_code: int, parsed: Variant) -> Dictionary:
	var err := {"error": "HTTP %d" % response_code, "status": response_code, "code": ""}
	if not parsed is Dictionary:
		return err
	var failure = parsed.get("error")
	# A failed event turn reports its error as an object: { "error": { code, message } };
	# a batch in which every event failed reports one per result.
	if failure == null and parsed.get("results") is Array and parsed["results"].size() > 0 and parsed["results"][0] is Dictionary:
		failure = parsed["results"][0].get("error")
	if failure is Dictionary:
		err["error"] = str(failure.get("message", err["error"]))
		err["code"] = str(failure.get("code", ""))
	elif failure is String:
		err["error"] = failure
	if parsed.get("code") is String:
		err["code"] = parsed["code"]
	if parsed.has("paymentUrl"):
		err["payment_url"] = parsed["paymentUrl"]
	if parsed.has("upgradeUrl"):
		err["upgrade_url"] = parsed["upgradeUrl"]
	if parsed.has("retryAfter"):
		err["retry_after"] = int(parsed["retryAfter"])
	if parsed.has("field"):
		err["field"] = parsed["field"]
	if parsed.has("plan"):
		err["plan"] = parsed["plan"]
	if parsed.has("limit"):
		err["limit"] = int(parsed["limit"])
	return err

func _fail(err: Dictionary) -> Dictionary:
	if err["status"] == 402 and err["code"] == "payment_required":
		payment_required.emit(err.get("payment_url", ""), err["error"])
	request_failed.emit(err)
	push_warning("AINPCEngine: request failed (HTTP %d %s): %s" % [err["status"], err["code"], err["error"]])
	return err
