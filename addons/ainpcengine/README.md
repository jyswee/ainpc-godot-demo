# AINPCEngine Godot Addon

GDScript client for integrating AI-powered NPCs into Godot 4 games. Addon version 1.3.0.

## Installation

Copy the `addons/ainpcengine/` folder into your project's `addons/` folder and enable
it in Project → Project Settings → Plugins. It ships in that folder of the demo project,
[github.com/jyswee/ainpc-godot-demo](https://github.com/jyswee/ainpc-godot-demo).

You need an API key: sign up at [ainpcengine.com](https://ainpcengine.com), pick a plan,
then create a game and a key in the Studio (Studio → API Keys). The same key works for
the REST client and the WebSocket client.

## Quick Start

```gdscript
var client := AINPCEngineClient.new()

func _ready() -> void:
    add_child(client)   # the client must be in the scene tree before its first call
    client.setup("https://ainpcengine.com", "npk_your_api_key", "my-rpg-game")

func talk_to(npc_id: String, message: String) -> void:
    var context := AINPCModels.game_context("village_square", "morning", "sunny")
    context["playerName"] = "Aria"   # optional: what the NPC calls the player

    var result = await client.say(npc_id, "player_1", message, context)
    if AINPCEngineClient.is_error(result):
        push_warning("%s (%s)" % [result.error, result.code])
        return
    print("NPC says: ", result.response.dialogue)
```

`player_id` is how the NPC remembers a player between sessions: use a stable id per player.

Optional context keys: `playerName` (display name), `situation` (one line on what is
happening right now), `style` (how to answer this turn) and `language` (a BCP-47 tag such
as `"fr"`; when unset the NPC speaks the language its persona implies).

Create each NPC once and keep its id (or find it again by name with `list_npcs()`):
an NPC created again on every run starts with no memory and counts against your plan.

## Error Handling

A failed call does not raise: it returns an error Dictionary, and the client emits
`request_failed(error)`. Check any result with `AINPCEngineClient.is_error(result)`.

| Key | Description |
|-----|-------------|
| `error` | Human-readable message |
| `status` | HTTP status (0 when there was no response) |
| `code` | Machine-readable code (table below; empty when the API gives none) |
| `payment_url` | Where to finish signing up or resubscribe (`payment_required`) |
| `upgrade_url` | The plan upgrade page, when a plan limit caused the error |
| `retry_after` | Seconds to wait before retrying (`event_rate`) |
| `field` | The rejected field (`invalid_field`) |
| `plan`, `limit` | Your plan and the limit that was hit, when reported |

| Code | Status | Meaning |
|------|--------|---------|
| `payment_required` | 402 | No active subscription (also emits `payment_required`) |
| `npc_limit` | 402 | Your plan's NPC count is reached |
| `feature_not_in_plan` | 402 | The feature is not part of your plan |
| `interaction_cap` | 429 | This month's interactions are used up |
| `event_rate` | 429 | Too many events this minute |
| `invalid_field` | 400 | An NPC edit was rejected; see `field` |
| `experts_failed`, `no_experts` | 503 | The NPC could not answer this turn; safe to retry |
| `voice_unavailable` | 403 | Voice is not currently offered |
| `network_error` | 0 | No response from the server |

Requests that fail are not counted as interactions.

## The NPC's mind

```gdscript
var mind = await client.get_mind(npc_id)   # schedule, psychology, beliefs, knowledge

var facts: Array = mind.knowledge
facts.append({"topic": "the old mine", "content": "The east shaft collapsed last winter."})
await client.save_knowledge(npc_id, facts)
```

A save replaces the whole section, so read it, change it and send it back.
`save_schedule`, `save_psychology` and `save_beliefs` work the same way. Which sections
you can edit depends on your plan (`get_editable_sections()`); a section outside it
returns `feature_not_in_plan`.

## WebSocket (Real-time)

The WebSocket takes the same API key and counts against the same plan limits as REST.

```gdscript
var ws := AINPCWebSocket.new()
add_child(ws)
ws.typing.connect(func(npc_id, _player_id): print(npc_id, " is thinking..."))
ws.response_received.connect(func(result): print(result.response.dialogue))
ws.server_error.connect(func(e): push_warning("Refused (%s): %s" % [e.get("code", ""), e.message]))
ws.closed.connect(func(code, reason): print("Closed: ", code, " ", reason))
ws.connect_to_server("wss://ainpcengine.com/ws", api_key, game_id)

# once `connected` has fired:
ws.send_event(npc_id, AINPCModels.game_event("player_dialogue", "player_1", "Hello!", context))
```

Close codes: `4001` the API key was not accepted, `4002` no game ID was given,
`4003` no active subscription (`AINPCWebSocket.CLOSE_*`).

## Methods

NPCs: `create_npc`, `get_npc`, `list_npcs`, `update_npc`, `delete_npc`, `get_roles`,
`get_editable_sections`, `generate_npc`, `generate_batch`, `regenerate_persona`.

Mind: `get_mind`, `save_mind_section`, `save_schedule`, `save_psychology`, `save_beliefs`,
`save_knowledge`.

Events: `send_event`, `send_batch_events`, `say`, `approach`, `player_left`,
`request_trade`, `start_combat`, `combat_ended`, `quest_accepted`, `quest_completed`,
`quest_failed`, `ambient_trigger`, `world_event`, `npc_interaction`.

Other: `get_stats`, `health`, `speak` (voice is not currently offered; returns `voice_unavailable`).

## Plans & Billing

Every account is on a paid plan; there is no free tier or trial. Until the subscription
is active, API calls return `payment_required` with the link to finish signing up in
`payment_url`. Plans and limits: [ainpcengine.com/pricing](https://ainpcengine.com/pricing).
