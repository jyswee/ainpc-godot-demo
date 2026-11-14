class_name AINPCWebSocket
extends Node

## WebSocket client for real-time NPC event streaming in Godot 4.
## Takes the same API key as the REST client and counts against the same plan limits.
##
## Usage:
##   var ws = AINPCWebSocket.new()
##   add_child(ws)
##   ws.typing.connect(_on_npc_typing)            # the NPC started on its reply
##   ws.response_received.connect(_on_npc_response)
##   ws.server_error.connect(_on_refused)         # event_rate, interaction_cap, payment_required
##   ws.closed.connect(_on_closed)                # close code and reason
##   ws.connect_to_server("wss://ainpcengine.com/ws", "key", "my-game")

## The server closed the connection: the API key was not accepted.
const CLOSE_INVALID_API_KEY := 4001
## The server closed the connection: no game ID was given.
const CLOSE_MISSING_GAME_ID := 4002
## The server closed the connection: the account has no active subscription.
const CLOSE_PAYMENT_REQUIRED := 4003

## An NPC answered. When the NPC could not answer, result has an "error"
## Dictionary ({ "code", "message" }) instead of a "response".
signal response_received(result: Dictionary)
## The server accepted an event and the NPC started on its reply.
signal typing(npc_id: String, player_id: String)
## Emitted when the server confirms the session ("connected" message).
signal connected(game_id: String)
signal disconnected(reason: String)
## The connection ended, with the close code (see the CLOSE_ constants) and reason.
## The code is -1 when this side closed it or the connection dropped.
signal closed(code: int, reason: String)
signal error_received(message: String)
## The server refused a message. error has "message" and, when the server gives
## them, "code" ("event_rate", "interaction_cap", "payment_required"), "npcId",
## "retryAfter" (seconds), "paymentUrl", "upgradeUrl", "plan" and "limit".
signal server_error(error: Dictionary)
## Emitted after a subscribe is acknowledged; npc_ids is the full current subscription list.
signal subscribed(npc_ids: Array)
## Emitted after an unsubscribe is acknowledged; npc_ids is the remaining subscription list.
signal unsubscribed(npc_ids: Array)
## Reserved for NPC state pushes; the server does not send this yet.
signal state_update(npc_id: String, data: Dictionary)

## Close code of the last connection that ended (-1: none yet, closed from this side, or dropped).
var last_close_code := -1

var _socket := WebSocketPeer.new()
var _is_connected := false
var _is_open := false  # between connect_to_server and the close being reported

func connect_to_server(base_url: String, api_key: String, game_id: String) -> void:
	var url := "%s?apiKey=%s&gameId=%s" % [base_url, api_key.uri_encode(), game_id.uri_encode()]
	_socket = WebSocketPeer.new()
	var err := _socket.connect_to_url(url)
	if err != OK:
		error_received.emit("Failed to connect: error code %d" % err)
		return
	_is_open = true
	set_process(true)

func disconnect_from_server() -> void:
	if _is_connected:
		_socket.close()
		_is_connected = false

func is_connected_to_server() -> bool:
	return _is_connected

func send_event(npc_id: String, event_data: Dictionary) -> void:
	if not _is_connected:
		return
	var data := event_data.duplicate()
	data["npcId"] = npc_id
	var msg := {"action": "event", "data": data}
	_socket.send_text(JSON.stringify(msg))

func subscribe(npc_ids: Array) -> void:
	if not _is_connected:
		return
	var msg := {"action": "subscribe", "npcIds": npc_ids}
	_socket.send_text(JSON.stringify(msg))

func unsubscribe(npc_ids: Array) -> void:
	if not _is_connected:
		return
	var msg := {"action": "unsubscribe", "npcIds": npc_ids}
	_socket.send_text(JSON.stringify(msg))

func _process(_delta: float) -> void:
	if not _is_open:
		return
	_socket.poll()

	var state := _socket.get_ready_state()

	if state == WebSocketPeer.STATE_OPEN:
		if not _is_connected:
			_is_connected = true
			# [signal connected] is emitted when the server sends its
			# "connected" confirmation message (includes the game id).
		while _socket.get_available_packet_count() > 0:
			var packet := _socket.get_packet()
			var text := packet.get_string_from_utf8()
			_handle_message(text)
	elif state == WebSocketPeer.STATE_CLOSED:
		# Also reached when the server turns the connection down before it opens.
		_is_connected = false
		_is_open = false
		last_close_code = _socket.get_close_code()
		var reason := _socket.get_close_reason()
		closed.emit(last_close_code, reason)
		disconnected.emit("Code %d: %s" % [last_close_code, reason])
		set_process(false)

func _handle_message(text: String) -> void:
	var parsed = JSON.parse_string(text)
	if not parsed is Dictionary:
		error_received.emit("Failed to parse message: %s" % text)
		return

	var type: String = parsed.get("type", "")

	match type:
		"response":
			var data = parsed.get("data", {})
			if data:
				response_received.emit(data)
		"typing":
			typing.emit(str(parsed.get("npcId", "")), str(parsed.get("playerId", "")))
		"connected":
			connected.emit(parsed.get("gameId", ""))
		"subscribed":
			subscribed.emit(parsed.get("npcIds", []))
		"unsubscribed":
			unsubscribed.emit(parsed.get("npcIds", []))
		"state_update":
			state_update.emit(parsed.get("npcId", ""), parsed.get("data", {}))
		"error":
			var refused: Dictionary = parsed.duplicate()
			refused.erase("type")
			refused["message"] = str(parsed.get("message", "Unknown error"))
			server_error.emit(refused)
			error_received.emit("Server error: %s" % refused["message"])
