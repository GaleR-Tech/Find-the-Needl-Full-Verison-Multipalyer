extends RefCounted

const MODULE_DIR := "res://mods/ftn_coop"
const GameBindings = preload("res://mods/ftn_coop/game_bindings.gd")
const FACTORY_CLOCK := "res://scripts/build/factory_clock.gd"
const HOTBAR_FIELDS := ["hotbar", "hotbar_page", "hotbar_pages"]
const SAVE_MODE_FIELDS := ["current_sandbox", "current_cozy", "new_run_tutorial", "current_power_rule"]
const BUILD_METADATA := ["blueprint_groups","power_tags","power_plugs","splitter_routes"]

const SCRIPT_PATHS := {
	"cfg": "res://autoload/cfg.gd",
	"saves": "res://autoload/save_manager.gd",
	"state": "res://autoload/game_state.gd",
	"tech": "res://autoload/tech.gd",
	"world": "res://scripts/world/world.gd",
}

var nodes: Dictionary = {}
var verified: Dictionary = {}
var guest_mode := false
var actors: Dictionary = {}
var _player_activity := {}
var _previous_frame: Dictionary = {}
var _save_origin: Dictionary = {}
var _guest_directory := ""
var _world_mode := Node.PROCESS_MODE_INHERIT
var _loose: RefCounted
var last_sync_error := ""
var _actor_factory: RefCounted
var _actor_epochs: Dictionary = {}
var _actor_serial := 0
var _collision_tree: SceneTree
var _guest_colliders: Dictionary = {}
var _restore_epoch := 0
var _closing_guest := false
var _guest_save_block := false
var _guest_world_block := false
var _settings_scope: RefCounted
var _quest_world_id := 0
var _quest_index := -1
var _quest_rows := -1
var _host_hotbar := {}
var _guest_quest: Dictionary = {}
var _shared_tools_scope: RefCounted
var _props_replica: RefCounted
var _local_peer := 0
var _guest_countdown: Dictionary = {}
var _emote_player := 0
var _emote_hands: Node3D
var _countdown_world_id := 0
var _guest_field: RefCounted
var _guest_view: RefCounted
var _tool_load_state: RefCounted
var _build_capture: RefCounted
var _factory_clock: Script
var _guest_belts: Dictionary = {}
var _guest_belts_ready := false
var _guest_belts_world := 0
var _belts_pending := false
var _belts_world_id := 0
var _belts_epoch := 0
var _belt_paths: Array[Node] = []
var _belt_paths_world := 0
var _guest_buildings_world := 0
var _guest_buildings: Array = []
var _guest_belt_spills: Node3D
var last_apply_timings := {}

func _clear_belt_records() -> void:
	if not nodes.has("world"): return
	var world: Node = nodes.world
	if _belt_paths_world!=world.get_instance_id():
		_belt_paths.clear()
		_collect_belt_paths(world)
		_belt_paths_world = world.get_instance_id()
	for path in _belt_paths:
		if not is_instance_valid(path): continue
		var run: Variant = path.get("run")
		if run is Object and run.has_method("clear"): run.call("clear")
	if nodes.has("builds"):
		for category in ["hay_lifts","hay_stairs"]:
			var machines: Variant = nodes.builds.get(category)
			if not machines is Array: continue
			for machine in machines:
				if not is_instance_valid(machine): continue
				var carried: Variant = machine.get("_carried")
				if not carried is Array: continue
				for row in carried:
					if row is Dictionary and row.get("draw") is Node and is_instance_valid(row.draw): row.draw.free()
				carried.clear()

func _collect_belt_paths(node: Node) -> void:
	if node.has_method("records_to_save"):
		var run: Variant = node.get("run")
		if run is Object and run.has_method("clear"): _belt_paths.append(node)
	for child in node.get_children(): _collect_belt_paths(child)

func _read_belts() -> Dictionary:
	if guest_mode and _guest_belts_ready and nodes.has("world") and _guest_belts_world==nodes.world.get_instance_id(): return _guest_belts.duplicate(true)
	return nodes.world.call("_belts_to_dict").duplicate(true)

func _queue_belt_render() -> void:
	var world_id: int = nodes.world.get_instance_id()
	if not _guest_belts_ready or _guest_belts_world!=world_id: return
	if _belts_pending and _belts_world_id==world_id: return
	_belts_epoch += 1
	_belts_pending = true
	_belts_world_id = world_id
	_render_belts.call_deferred(world_id,_belts_epoch)

func _render_belts(world_id: int, epoch: int) -> void:
	if epoch!=_belts_epoch: return
	_belts_pending = false
	if not guest_mode or not _guest_belts_ready or _guest_belts_world!=world_id or not nodes.has("world") or not is_instance_valid(nodes.world) or nodes.world.get_instance_id()!=world_id or not nodes.has("saves"): return
	# Native load import adds cargo and spills blocked records into props.
	# Clear only the guest run storage; clear_path() would destroy the belt
	# geometry and spill its load. The host's simulation is never touched.
	_clear_belt_records()
	_clear_guest_belt_spills()
	var before: Array = nodes.props.get("items").duplicate()
	nodes.saves.set("_pending_belts",_guest_belts.duplicate(true))
	nodes.world.call("_restore_belts")
	# The native save importer may turn blocked cargo into new world bodies.
	# Keep its fallback appearance, but isolate it from authoritative props and
	# interactions. These meshes last only until the next conveyor refresh.
	var after: Array = nodes.props.get("items").duplicate()
	for body in after:
		if not is_instance_valid(body) or body in before: continue
		if not is_instance_valid(_guest_belt_spills):
			_guest_belt_spills = Node3D.new()
			_guest_belt_spills.name = "FtnGuestBeltFallbackVisuals"
			_guest_belt_spills.process_mode = Node.PROCESS_MODE_DISABLED
			nodes.world.add_child(_guest_belt_spills)
		_copy_belt_fallback_meshes(body)
		nodes.props.call("remove",body)

func _clear_guest_belt_spills() -> void:
	if is_instance_valid(_guest_belt_spills): _guest_belt_spills.free()
	_guest_belt_spills = null

func _copy_belt_fallback_meshes(source: Node) -> void:
	var copy: GeometryInstance3D
	if source is MeshInstance3D and source.mesh!=null:
		var mesh := MeshInstance3D.new()
		mesh.mesh = source.mesh
		for index in range(source.mesh.get_surface_count()): mesh.set_surface_override_material(index,source.get_surface_override_material(index))
		copy = mesh
	elif source is MultiMeshInstance3D and source.multimesh!=null:
		var mesh := MultiMeshInstance3D.new()
		mesh.multimesh = source.multimesh
		copy = mesh
	if copy!=null:
		copy.material_override = source.material_override
		copy.material_overlay = source.material_overlay
		copy.cast_shadow = source.cast_shadow
		_guest_belt_spills.add_child(copy)
		copy.global_transform = source.global_transform
		copy.visible = source.is_visible_in_tree()
	for child in source.get_children(): _copy_belt_fallback_meshes(child)

func _tool_loads() -> RefCounted:
	if _tool_load_state==null: _tool_load_state = load(MODULE_DIR+"/tool_load_state.gd").new()
	return _tool_load_state

func read_local_tool_load() -> Dictionary:
	if not guest_mode or not nodes.has("player"): return {}
	return _tool_loads().selected(_local_peer,int(nodes.player.get("current_tool")))

func probe(root: Node) -> Dictionary:
	if root == null or not is_instance_valid(root):
		return {"ok": false, "code": "ROOT_MISSING", "value": null}
	bind(root)
	var bindings: RefCounted = load(MODULE_DIR + "/game_bindings.gd").new()
	for available in candidate_report().values():
		if available != true:
			return {"ok": false, "code": "CAPABILITY_MISSING", "value": null}
	if nodes.world.get("_built")!=true: return _error("WORLD_NOT_READY")
	if not Engine.has_singleton("Steam") or not ClassDB.class_exists("SteamMultiplayerPeer"):
		return {"ok": false, "code": "CAPABILITY_MISSING", "value": null}
	verified = bindings.verified_evidence(game_build())
	return bindings.check_evidence(verified)

func game_build() -> String:
	var steamapps := OS.get_executable_path().get_base_dir().get_base_dir().get_base_dir()
	var manifest := FileAccess.open(steamapps.path_join("appmanifest_%s.acf" % GameBindings.STEAM_APP_ID), FileAccess.READ)
	if manifest == null or manifest.get_length() > 65536:
		return ""
	var content := manifest.get_as_text()
	manifest.close()
	return _manifest_build(OS.get_executable_path(),content)

func _manifest_build(executable: String, content: String) -> String:
	var pattern := RegEx.new()
	pattern.compile('"appid"\\s+"([0-9]+)"')
	var app := pattern.search(content)
	if app==null or app.get_string(1)!=GameBindings.STEAM_APP_ID: return ""
	pattern.compile('"installdir"\\s+"([^"/\\\\]+)"')
	var directory := pattern.search(content)
	if directory==null or directory.get_string(1).to_lower()!=executable.replace("\\","/").get_base_dir().get_file().to_lower(): return ""
	pattern.compile('"buildid"\\s+"([0-9]+)"')
	var matched := pattern.search(content)
	return matched.get_string(1) if matched != null else ""

func bind(root: Node) -> Dictionary:
	nodes.clear()
	# Autoloads and the world are direct children of the scene root.
	var candidates: Array[Node] = [root]
	candidates.append_array(root.get_children())
	for candidate in candidates:
		var script: Script = candidate.get_script() as Script
		if script == null:
			continue
		for role in SCRIPT_PATHS:
			if script.resource_path == SCRIPT_PATHS[role]:
				nodes[role] = candidate
	if nodes.has("world"):
		for role in ["field", "player", "builds", "props", "live"]:
			var member: Variant = nodes.world.get(role)
			if member is Node:
				nodes[role] = member
	if nodes.has("world") and _factory_clock==null and ResourceLoader.exists(FACTORY_CLOCK):
		_factory_clock = load(FACTORY_CLOCK)
	return candidate_report()

func _join_factory_step() -> void:
	# The V20.4 factory can still be writing belt and machine state off-thread.
	if _factory_clock!=null: _factory_clock.call("join_now")

func candidate_report() -> Dictionary:
	var report := {}
	for role in SCRIPT_PATHS:
		report[role] = nodes.has(role)
	for role in ["field", "player", "builds", "props", "live"]:
		report[role] = nodes.has(role)
	var checks := {
		"saves": ["build_payload", "use_scratch_dir", "use_player_saves", "write_file", "begin_load"],
		"state": ["to_dict", "from_dict"],
		"tech": ["to_dict", "from_dict"],
		"world": ["save_now", "_belts_to_dict"],
		"builds": ["to_array", "from_array"],
		"props": ["to_array", "from_array"],
		"player": ["set_look", "_active_tool_primary", "_accepts_input"],
	}
	for role in checks:
		for method in checks[role]:
			report[role + "." + method] = nodes.has(role) and nodes[role].has_method(method)
	return report

func read_local_pose() -> Dictionary:
	if not nodes.has("player") or not is_instance_valid(nodes.player):
		return {"ok": false, "code": "PLAYER_MISSING", "value": null}
	var player: Node3D = nodes.player
	var rotation := player.global_rotation
	var head: Variant = player.get("head")
	if head is Node3D: rotation.x = head.rotation.x
	var pose := {"position":player.global_position,"rotation":rotation}
	var tool: Variant = player.get("current_tool")
	if typeof(tool)==TYPE_INT: pose.tool = tool
	if player is CharacterBody3D and player.has_method("crouch_amount"):
		var speed := Vector2(player.velocity.x,player.velocity.z).length()
		var air := 0.0 if player.is_on_floor() else (-1.0 if player.velocity.y < -1.0 else 1.0)
		pose.motion = Vector3(minf(speed,24.0),clampf(float(player.call("crouch_amount")),0.0,1.0),air)
	return {"ok":true,"code":"OK","value":pose}

func local_emote_hands() -> Node3D:
	const EMOTES := "res://scripts/player/emotes.gd"
	var player := local_player_body()
	if player==null: return null
	var id := player.get_instance_id()
	if _emote_player!=id:
		_emote_player = id
		_emote_hands = load(EMOTES).hands_of(player) if ResourceLoader.exists(EMOTES) else null
	return _emote_hands if is_instance_valid(_emote_hands) else null

func read_local_emote() -> String:
	var hands := local_emote_hands()
	return String(hands.call("emote_id")) if is_instance_valid(hands) else ""

func set_local_spawn(transform: Transform3D) -> Dictionary:
	if not nodes.has("player") or not _safe_native_data(transform,0) or transform.origin.length()>2048.0: return _error("POSE_INVALID")
	nodes.player.global_transform = transform
	return _ok()

func local_player_body() -> CharacterBody3D:
	return nodes.get("player") as CharacterBody3D

func read_marker_target() -> Dictionary:
	var player := local_player_body()
	if player==null or not player.is_inside_tree(): return _error("WORLD_NOT_READY")
	var camera: Variant = player.get("camera")
	if not camera is Camera3D or not camera.is_inside_tree(): return _error("MARKER_NO_SURFACE")
	var origin: Vector3 = camera.global_position
	var target: Vector3 = origin-camera.global_basis.z*50.0
	var query := PhysicsRayQueryParameters3D.create(origin,target,0xffffffff,[player.get_rid()])
	var hit: Dictionary = player.get_world_3d().direct_space_state.intersect_ray(query)
	if hit.is_empty() or not hit.get("position") is Vector3 or not hit.position.is_finite() or player.global_position.distance_to(hit.position)>50.0: return _error("MARKER_NO_SURFACE")
	return _ok(hit.position)

func marker_input_allowed() -> bool:
	return Input.mouse_mode==Input.MOUSE_MODE_CAPTURED

func set_local_look(yaw: float, pitch: float) -> void:
	if not guest_mode or not is_finite(yaw) or not is_finite(pitch): return
	var player := local_player_body()
	if player==null: return
	if player.has_method("set_look"): player.call("set_look",yaw,clampf(pitch,-1.5,1.5))
	else: player.rotation.y = yaw

func select_local_tool(index: int) -> Dictionary:
	if not guest_mode: return _error("HOST_ONLY")
	if not nodes.has("player") or index<0 or index>GameBindings.BUILD_TOOL: return _error("ACTION_INVALID")
	if not bool(nodes.player.call("is_tool_unlocked",index)): return _error("TOOL_LOCKED")
	nodes.player.call("_set_tool",index,true)
	if nodes.player.has_method("_sync_hands"): nodes.player.call("_sync_hands")
	return _ok()

func select_hotbar_slot(index: int) -> void:
	if guest_mode and nodes.has("player") and index>=0 and index<10:
		# Number keys address the compact visible bar, not hidden tool indices.
		nodes.player.call("select_hotbar_key",index)
		if nodes.player.has_method("_sync_hands"): nodes.player.call("_sync_hands")

func handle_hotbar_page_input(event: InputEvent) -> bool:
	if not guest_mode or not nodes.has("player") or not nodes.player.has_method("page_input"): return false
	return nodes.player.call("page_input",event)==true

func capture_forcetron_input(event: InputEvent) -> String:
	if not guest_mode or not nodes.has("player") or nodes.player.get("current_tool")!=GameBindings.FORCETRON_TOOL or event.is_echo(): return ""
	for action in ["forcetron_mode","forcetron_filter"]:
		if InputMap.has_action(action) and event.is_action_pressed(action): return action
	return ""

func read_actor_equipment(peer: int) -> Dictionary:
	return {"tool":int(actors[peer].get("current_tool"))} if actors.has(peer) and is_instance_valid(actors[peer]) else {}

func read_actor_build_state(peer: int) -> Dictionary:
	if not actors.has(peer) or not is_instance_valid(actors[peer]) or actors[peer].get("current_tool")!=GameBindings.BUILD_TOOL: return {}
	var actor: Node = actors[peer]
	var tool: Node = actor.get("build")
	var state := {"id":actor.get("build_id"),"state":tool.get("_state"),"anchor":tool.get("_anchor")}
	if state.id=="underground_belt": state.underground_away = tool.get("_ug_anchor_away")
	return state

func apply_local_build_state(value: Dictionary) -> Dictionary:
	if not value.get("id") is String or value.id.length()>100 or not _safe_native_data(value,0): return _error("ACTION_INVALID")
	if typeof(value.get("state"))!=TYPE_INT or value.state<0 or value.state>16 or not value.get("anchor") is Vector3 or value.anchor.length()>2048.0: return _error("ACTION_INVALID")
	var underground: bool = value.id=="underground_belt"
	if value.size()!=(4 if underground else 3): return _error("ACTION_INVALID")
	if underground and (not value.get("underground_away") is Vector3 or value.underground_away.length_squared()>1.001):
		return _error("ACTION_INVALID")
	if not guest_mode or not nodes.has("player"): return _error("WORLD_NOT_READY")
	var player: Node = nodes.player
	if player.get("current_tool")!=GameBindings.BUILD_TOOL or player.get("build_id")!=value.id: return _ok()
	var tool: Node = player.get("build")
	tool.set("_state",value.state)
	tool.set("_anchor",value.anchor)
	if underground: tool.set("_ug_anchor_away",value.underground_away)
	# Only restore the confirmed construction stage. Calling primary() here
	# would spend money and create an unauthorized local building.
	return _ok()

func apply_local_equipment(value: Dictionary) -> Dictionary:
	if value.size()!=1 or typeof(value.get("tool"))!=TYPE_INT or value.tool<0 or value.tool>GameBindings.BUILD_TOOL: return _error("ACTION_INVALID")
	if not guest_mode or not nodes.has("player"): return _error("WORLD_NOT_READY")
	if nodes.player.get("current_tool")==value.tool: return _ok()
	return select_local_tool(value.tool)

func start_shared_tools() -> void:
	stop_shared_tools()
	if not nodes.has("state") or not nodes.has("player") or not nodes.player.has_method("tool_unlock"): return
	var ids := []
	for index in range(GameBindings.BUILD_TOOL): ids.append(nodes.player.call("tool_unlock",index))
	_shared_tools_scope = load(MODULE_DIR+"/shared_tools.gd").new()
	_shared_tools_scope.configure(nodes.state,ids)

func stop_shared_tools() -> void:
	if _shared_tools_scope!=null: _shared_tools_scope.close()
	_shared_tools_scope = null
	if _build_capture!=null: _build_capture.close()

func try_shared_tool_pickup(actor: Node) -> bool:
	if _shared_tools_scope==null or not nodes.has("props") or actor==null: return false
	var carry: Node = actor.get("carry")
	if carry==null or not carry.has_method("_probe"): return false
	var item: Variant = carry.call("_probe",false)
	if not item is Node3D or not nodes.props.get("items").has(item): return false
	var id: Variant = item.get("tool_id")
	if not id is String or not _shared_tools_scope.contains(id): return false
	actor.call("equip_tool_id",id)
	var index := int(actor.get("current_tool"))
	if actor.call("tool_unlock",index)!=id: return false
	nodes.props.call("remove",item)
	return true

func select_local_build(id: String) -> Dictionary:
	if not guest_mode: return _error("HOST_ONLY")
	if not nodes.has("world") or not nodes.has("player"): return _error("WORLD_NOT_READY")
	var catalogue: Node = nodes.world.get("catalog_panel")
	if catalogue==null or not catalogue.get("_tiles") is Dictionary or not catalogue.get("_tiles").has(id): return _error("ACTION_INVALID")
	nodes.player.call("equip_build",id)
	return _ok() if nodes.player.get("build_id")==id else _error("BUILD_LOCKED")

func selected_build_id() -> String:
	if not guest_mode or not nodes.has("player"): return ""
	var id: Variant = nodes.player.get("build_id")
	return id if id is String else ""

func set_local_peer(peer: int) -> void:
	_local_peer = peer

func replication_players() -> Dictionary:
	var players := actors.duplicate()
	# Peer1 is the playable native host in the normal Steam mod.
	if nodes.has("player") and is_instance_valid(nodes.player): players[1] = nodes.player
	return players

func _prop_module() -> RefCounted:
	if _props_replica==null: _props_replica = load(MODULE_DIR+"/prop_replica.gd").new()
	return _props_replica

func pump_local_preview(delta: float) -> void:
	if not guest_mode or not nodes.has("player") or nodes.player.get("current_tool")!=GameBindings.BUILD_TOOL: return
	var build: Node = nodes.player.get("build")
	if build!=null: build.call("_frame",delta)

func shared_summary() -> Dictionary:
	if not nodes.has("state") or not is_instance_valid(nodes.state): return {}
	return {"money":nodes.state.get("money"),"needles":nodes.state.get("needles_found")}

func _settings() -> RefCounted:
	if _settings_scope==null: _settings_scope = load(MODULE_DIR+"/shared_settings.gd").new()
	if nodes.has("cfg") and is_instance_valid(nodes.cfg): _settings_scope.configure(nodes.cfg)
	return _settings_scope

func read_shared_settings() -> Dictionary:
	return _settings().capture()

func apply_shared_settings(values: Variant) -> Dictionary:
	return _settings().accept(values)

func maintain_shared_settings() -> Dictionary:
	return _settings().enforce()

func restore_shared_settings() -> void:
	if _settings_scope!=null: _settings_scope.release()

func update_shared_setting(key: String, value: Variant) -> Dictionary:
	if guest_mode: return _error("HOST_ONLY")
	return _settings().update_host(key,value)

func update_shared_settings(values: Variant) -> Dictionary:
	if guest_mode: return _error("HOST_ONLY")
	return _settings().update_host_values(values)

func guest_options() -> Dictionary:
	var result := {"tools":[],"shop":[],"buildings":[],"upgrades":[]}
	if not guest_mode or not nodes.has("world") or not nodes.has("player"): return result
	var tool_names := ["Hand","Schaufel","Heugabel","Besen","Spielzeug","Metalldetektor","Hofsauger","Feuerzeug","Forcetron"]
	for index in range(tool_names.size()):
		if bool(nodes.player.call("is_tool_unlocked",index)): result.tools.append({"id":index,"label":tool_names[index],"label_key":tool_names[index]})
	var shop_names := {"wheelbarrow":"Schubkarre","spade":"Spaten","pitchfork":"Heugabel","bucket":"Eimer","sand_shovel":"Sandschaufel"}
	var shop: Node = nodes.world.get("shop")
	if shop!=null:
		for id in shop.call("display_ids"):
			if shop_names.has(id):
				var price := float(shop.call("live_price",id))
				result.shop.append({"id":id,"label":shop_names[id]+" · %.0f $" % price,"label_key":shop_names[id],"price":price})
	var catalogue: Node = nodes.world.get("catalog_panel")
	if catalogue!=null and catalogue.get("_tiles") is Dictionary:
		for id in catalogue.get("_tiles"):
			var title := _native_control_title(catalogue.get("_tiles")[id])
			if not title.is_empty(): result.buildings.append({"id":id,"label":title.get_slice("\n",0).left(100)})
	var research: Node = nodes.world.get("tech_panel")
	if research!=null and research.get("_cards") is Dictionary:
		for id in research.get("_cards"):
			var title := _native_control_title(research.get("_cards")[id])
			if not title.is_empty(): result.upgrades.append({"id":id,"label":title})
	return result

func _native_control_title(value: Variant) -> String:
	var queue: Array = [value]
	var count := 0
	while not queue.is_empty() and count<96:
		var item: Variant = queue.pop_front()
		count += 1
		if item is Label and not item.text.strip_edges().is_empty(): return item.text.strip_edges().left(100)
		if item is RichTextLabel and not item.get_parsed_text().strip_edges().is_empty(): return item.get_parsed_text().strip_edges().left(100)
		if item is Node: queue.append_array(item.get_children())
		elif item is Dictionary: queue.append_array(item.values())
	return ""

func capture_world() -> Dictionary:
	if not nodes.has("world") or not nodes.has("saves"):
		return {"ok": false, "code": "CAPABILITY_MISSING", "value": null}
	var world: Node = nodes.world
	var saves: Node = nodes.saves
	if not is_instance_valid(world) or not is_instance_valid(saves): return _error("WORLD_NOT_READY")
	if not world.has_method("save_now") or not saves.has_method("_read"):
		return {"ok": false, "code": "CAPABILITY_MISSING", "value": null}
	if bool(world.get("block_save")) or bool(saves.get("block_save")):
		return {"ok": false, "code": "HOST_ONLY", "value": null}
	if not bool(world.get("_built")):
		return {"ok": false, "code": "WORLD_NOT_READY", "value": null}
	_join_factory_step()
	# Let the game account for tools, machines and loose hay in its own format.
	var slot := int(saves.get("current_slot"))
	var path: String = saves.call("slot_path",slot)
	var directory: String = saves.call("save_dir")
	if slot<0 or slot>999 or not path.begins_with(directory.trim_suffix("/")+"/"): return _error("SAVE_PATH_INVALID")
	if saves.has_method("finish_write"): saves.call("finish_write")
	var backup := ""
	if FileAccess.file_exists(path):
		var prepared := _backup_host_slot(path)
		if not prepared.ok: return prepared
		backup = prepared.value
	var saved: bool = world.call("save_now", false)==true
	if saves.has_method("finish_write"):
		saves.call("finish_write")
	if not saved:
		return _failed_host_save(backup,path,"SAVE_FAILED")
	var payload: Variant = saves.call("_read",slot)
	if not payload is Dictionary or payload.is_empty():
		return _failed_host_save(backup,path,"SNAPSHOT_INVALID")
	return {"ok": true, "code": "OK", "value": payload}

func save_host_world() -> Dictionary:
	if guest_mode or not _save_origin.is_empty(): return _error("HOST_ONLY")
	var saved := capture_world()
	if saved.ok: return _ok()
	if saved.code=="SAVE_FAILED" and nodes.world.has_method("save_fail_text"):
		var reason: String = nodes.world.call("save_fail_text")
		if not reason.strip_edges().is_empty(): saved.value = reason
	return saved

func _backup_host_slot(path: String) -> Dictionary:
	var source := FileAccess.open(path,FileAccess.READ)
	if source==null or source.get_length()>256*1024*1024: return _error("SAVE_BACKUP_FAILED")
	var bytes := source.get_buffer(source.get_length())
	source.close()
	if bytes.is_empty(): return _error("SAVE_BACKUP_FAILED")
	var backup := path+".ftn-coop-last-good"
	var temporary := backup+".tmp-"+Crypto.new().generate_random_bytes(8).hex_encode()
	var file := FileAccess.open(temporary,FileAccess.WRITE)
	if file==null: return _error("SAVE_BACKUP_FAILED")
	file.store_buffer(bytes)
	file.flush()
	var error := file.get_error()
	file.close()
	if error!=OK or FileAccess.get_file_as_bytes(temporary)!=bytes: return _error("SAVE_BACKUP_FAILED")
	if DirAccess.rename_absolute(temporary,backup)!=OK: return _error("SAVE_BACKUP_FAILED")
	return _ok(backup)

func _failed_host_save(backup: String, path: String, code: String) -> Dictionary:
	if not backup.is_empty() and DirAccess.rename_absolute(backup,path)!=OK: return _error("SAVE_RECOVERY_FAILED")
	return _error(code)

func prepare_actor(peer_id: int) -> Dictionary:
	if guest_mode or peer_id <= 1 or not nodes.has("player") or not nodes.has("world"): return _error("ACTOR_NOT_READY")
	if actors.has(peer_id): return _ok(actors[peer_id])
	_actor_serial += 1
	var epoch := _actor_serial
	_actor_epochs[peer_id] = epoch
	if _actor_factory==null: _actor_factory = load(MODULE_DIR+"/native_actor.gd").new()
	var factory := _actor_factory
	var created: Dictionary = factory.create(nodes.player,nodes.world,peer_id)
	if not created.ok: return created
	var actor: Node = created.value
	await nodes.world.get_tree().process_frame
	if epoch!=_actor_epochs.get(peer_id,-1) or guest_mode or not is_instance_valid(actor):
		if is_instance_valid(actor): actor.queue_free()
		return _error("ACTOR_CANCELED")
	var bound: Dictionary = factory.bind_tools(actor,nodes.player)
	if not bound.ok:
		actor.queue_free()
		return bound
	actor.global_transform = nodes.player.global_transform
	actors[peer_id] = actor
	return _ok(actor)

func remove_actor(peer_id: int) -> void:
	_player_activity.erase(peer_id)
	_actor_serial += 1
	_actor_epochs[peer_id] = _actor_serial
	if not actors.has(peer_id): return
	var actor: Node = actors[peer_id]
	if is_instance_valid(actor):
		# Return held resources through the game's own release paths.
		actor.call("drop_active_tool")
		if actor.get("hand") is Node: actor.get("hand").call("drop_held")
		if actor.get("carry") is Node: actor.get("carry").call("drop_all")
		actor.queue_free()
	actors.erase(peer_id)
	pump_shared_activity()

func observe_player_activity(peer: int, pose: Dictionary, elapsed: float) -> void:
	if guest_mode or peer<=1 or not actors.get(peer) is CharacterBody3D or not is_instance_valid(actors[peer]): return
	if not pose.get("position") is Vector3 or not pose.position.is_finite() or not is_finite(elapsed) or elapsed<=0 or elapsed>1.0: return
	var actor: CharacterBody3D = actors[peer]
	var velocity := Vector3.ZERO
	if _player_activity.has(peer):
		velocity = (pose.position-_player_activity[peer].position)/elapsed
		# A spawn/teleport does not count as walking or sprinting.
		if velocity.length()>10.5: velocity = Vector3.ZERO
	actor.velocity = velocity
	actor.set("_sprinting",Vector2(velocity.x,velocity.z).length()>5.0)
	_player_activity[peer] = {"position":pose.position,"at":Time.get_ticks_msec()}
	pump_shared_activity()

func pump_shared_activity() -> void:
	if guest_mode or not nodes.has("world") or not is_instance_valid(nodes.world): return
	var missions: Variant = nodes.world.get("missions")
	if not missions is Node: return
	var selected: Node = nodes.get("player")
	var best: float = selected.velocity.length_squared() if selected is CharacterBody3D else 0.0
	for peer in _player_activity:
		var actor: Variant = actors.get(peer)
		if not actor is CharacterBody3D or not is_instance_valid(actor): continue
		if Time.get_ticks_msec()-_player_activity[peer].at>500:
			actor.velocity = Vector3.ZERO
			actor.set("_sprinting",false)
		var speed: float = actor.velocity.length_squared()
		if speed>best: selected = actor; best = speed
	if is_instance_valid(selected): missions.set("player",selected)

func update_actor_pose(peer_id: int, pose: Dictionary) -> Dictionary:
	if guest_mode or not actors.has(peer_id): return _error("ACTOR_NOT_READY")
	if not pose.get("position") is Vector3 or not pose.get("rotation") is Vector3: return _error("POSE_INVALID")
	var position: Vector3 = pose.position
	var rotation: Vector3 = pose.rotation
	if not position.is_finite() or not rotation.is_finite() or position.length() > 2048.0: return _error("POSE_INVALID")
	if pose.has("tool"):
		if typeof(pose.tool)!=TYPE_INT or pose.tool<0 or pose.tool>GameBindings.BUILD_TOOL: return _error("POSE_INVALID")
		if actors[peer_id].get("current_tool")!=pose.tool:
			if not bool(actors[peer_id].call("is_tool_unlocked",pose.tool)): return _error("TOOL_LOCKED")
	actors[peer_id].global_position = position
	actors[peer_id].call("set_look",rotation.y,clampf(rotation.x,-1.5,1.5))
	if pose.has("tool"):
		if actors[peer_id].get("current_tool")!=pose.tool:
			actors[peer_id].call("_set_tool",pose.tool,true)
	if actors[peer_id].has_method("_sync_hands"): actors[peer_id].call("_sync_hands")
	return _ok()

func host_action_captures_world() -> bool:
	# Successful native actions compare the complete post-action world with the
	# last accepted frame, including intervening automatic machine progress.
	return true

func apply_host_action(actor_id: int, kind: String, payload: Dictionary) -> Dictionary:
	if kind not in ["dig","place","blueprint_place","demolish","purchase","upgrade","needle_collect","item_interact","machine_config","menu_open"]: return _error("ACTION_INVALID")
	if guest_mode: return _error("HOST_ONLY")
	if not actors.has(actor_id) or not is_instance_valid(actors[actor_id]): return _error("ACTOR_NOT_READY")
	var actor: Node = actors[actor_id]
	if _previous_frame.is_empty():
		_previous_frame = _live_frame()
		if _previous_frame.is_empty(): return _error(last_sync_error if not last_sync_error.is_empty() else "WORLD_NOT_READY")
	_join_factory_step()
	var result := _perform_action(actor,kind,payload)
	if not result.ok: return result
	var missions: Node = nodes.world.get("missions")
	if missions!=null and missions.has_method("_watch"):
		var previous: Node = missions.get("player")
		missions.set("player",actor)
		# Observe native action counters without advancing the simulation clock.
		missions.call("_watch",0.0)
		missions.set("player",previous)
	var frame := _live_frame()
	if frame.is_empty(): return _error(last_sync_error if not last_sync_error.is_empty() else "WORLD_NOT_READY")
	var patch := _difference(_previous_frame,frame)
	_previous_frame = frame
	var event := {"kind":kind,"actor":actor_id,"patch":patch}
	if kind=="blueprint_place": event.blueprint_id = result.value
	if kind=="item_interact" and payload.get("operation") in ["forcetron_mode","forcetron_filter"]:
		event.forcetron = result.value
	return _ok(event)

func _perform_action(actor: Node, kind: String, payload: Dictionary) -> Dictionary:
	match kind:
		"menu_open":
			if payload.size()!=1 or payload.get("menu") not in ["tech","catalog"]: return _error("ACTION_INVALID")
			var panel: Node = nodes.world.get("tech_panel" if payload.menu=="tech" else "catalog_panel")
			var missions: Node = nodes.world.get("missions")
			if panel==null or missions==null or not panel.has_method("set_open") or not panel.has_method("is_open") or not missions.has_method("_watch"): return _error("CAPABILITY_MISSING")
			var was_open: bool = panel.call("is_open")
			var tree: SceneTree = nodes.world.get_tree()
			var paused := tree.paused
			var mouse := Input.mouse_mode
			var focused: Control = nodes.world.get_viewport().gui_get_focus_owner()
			var menu_states := []
			for name in ["tech_panel","catalog_panel"]:
				var menu: Variant = nodes.world.get(name)
				if menu is Node and menu.has_method("is_open") and menu.has_method("set_open"):
					menu_states.append({"panel":menu,"opened":menu.call("is_open")})
			var previous: Node = missions.get("player")
			missions.set("player",actor)
			panel.call("set_open",true)
			missions.call("_watch",0.0)
			panel.call("set_open",was_open)
			for state in menu_states:
				if state.panel.call("is_open")!=state.opened: state.panel.call("set_open",state.opened)
			if is_instance_valid(focused): focused.grab_focus()
			else: nodes.world.get_viewport().gui_release_focus()
			missions.set("player",previous)
			tree.paused = paused
			Input.mouse_mode = mouse
		"dig":
			if not payload.get("pressed") is bool: return _error("ACTION_INVALID")
			actor.call("_active_tool_primary",payload.pressed)
		"needle_collect":
			var hand: Node = actor.get("hand")
			if payload.get("operation","")=="deposit":
				var cabinet: Variant = hand.call("deposit_target")
				if not cabinet is Node3D: cabinet = actor.call("_cabinet_under")
				if not cabinet is Node3D: cabinet = actor.get("build").call("dismantle_target")
				if not cabinet is Node3D or cabinet not in nodes.builds.get("cabinets") or actor.global_position.distance_to(cabinet.global_position)>3.0: return _error("OUT_OF_REACH")
				if not bool(hand.call("deposit_into",cabinet)): return _error("ACTION_REFUSED")
			else: hand.call("primary")
		"place":
			var id: Variant = payload.get("id")
			var catalog: Node = nodes.world.get("catalog_panel")
			if not id is String or catalog == null or not catalog.get("_tiles") is Dictionary or not catalog.get("_tiles").has(id): return _error("ACTION_INVALID")
			if actor.get("build_id")!=id or actor.get("current_tool")!=GameBindings.BUILD_TOOL: actor.call("equip_build",id)
			if actor.get("build_id") != id: return _error("BUILD_LOCKED")
			actor.get("build").call("_frame",0.016)
			var status: Dictionary = actor.get("build").call("status")
			if status.get("ok") != true: return _error("PLACEMENT_REFUSED")
			actor.get("build").call("primary")
		"blueprint_place":
			return load(MODULE_DIR+"/guest_blueprints.gd").new().apply_host(actor,payload)
		"demolish":
			var tool: Node = actor.get("build")
			var target: Variant = tool.call("dismantle_target")
			if not target is Node3D or actor.global_position.distance_to(target.global_position) > 8.0: return _error("OUT_OF_REACH")
			# A guest tap has no native hold confirmation for a stocked silo.
			if nodes.has("builds") and target in nodes.builds.get("silos"):
				if int(target.get("stored"))>0 or not target.get("queued").is_empty() or not target.get("pending_needles").is_empty():
					return _error("SILO_HOST_ONLY")
			tool.call("dismantle",target,false)
		"purchase":
			var shop: Node = nodes.world.get("shop")
			var id: Variant = payload.get("id")
			if shop == null or not id is String or id not in shop.call("display_ids"): return _error("ACTION_INVALID")
			if not bool(shop.call("is_near",actor.global_position)): return _error("OUT_OF_REACH")
			var price := float(shop.call("live_price",id))
			if not bool(nodes.state.call("can_afford",price)): return _error("INSUFFICIENT_FUNDS")
			var menu: Node = nodes.world.get("shop_menu")
			var previous_player: Node = menu.get("player")
			var previous_open := bool(menu.get("_open"))
			var money_before := float(nodes.state.get("money"))
			menu.set("player",actor)
			menu.set("_open",true)
			menu.call("_on_buy",id)
			menu.set("player",previous_player)
			menu.set("_open",previous_open)
			if float(nodes.state.get("money")) >= money_before: return _error("PURCHASE_REFUSED")
		"upgrade":
			var id: Variant = payload.get("id")
			var panel: Node = nodes.world.get("tech_panel")
			if not id is String or panel == null or not panel.get("_cards") is Dictionary or not panel.get("_cards").has(id): return _error("ACTION_INVALID")
			if not bool(nodes.tech.call("buy",id)): return _error("PURCHASE_REFUSED")
		"item_interact":
			match payload.get("operation"):
				"secondary":
					var event := InputEventAction.new()
					event.action = "secondary"
					event.pressed = true
					actor.call("_unhandled_input",event)
				"pick":
					if not try_shared_tool_pickup(actor): actor.get("carry").call("try_pick",false,false)
				"drop":
					actor.call("drop_active_tool")
					actor.get("hand").call("drop_held")
					actor.get("carry").call("drop_all")
				"throw": actor.call("throw_active_tool")
				"forcetron_mode", "forcetron_filter":
					if payload.size()!=1 or actor.get("current_tool")!=GameBindings.FORCETRON_TOOL: return _error("ACTION_INVALID")
					var tool: Node = actor.get("forcetron")
					if not is_instance_valid(tool): return _error("CAPABILITY_MISSING")
					tool.call("step_reach" if payload.operation=="forcetron_mode" else "toggle_filter")
					return _ok({"reach":tool.get("reach"),"filter":tool.get("only_kind")})
				_: return _error("ACTION_INVALID")
		"machine_config":
			if payload.has("operation"):
				return load(MODULE_DIR+"/specialist_actions.gd").apply(actor,nodes.world,nodes.builds,payload)
			if not payload.get("switched_off") is bool: return _error("ACTION_INVALID")
			var machine: Variant = actor.call("_console_under")
			if not machine is Node3D: machine = actor.call("_scanner_under")
			if not machine is Node3D: machine = actor.get("build").call("dismantle_target")
			if not machine is Node3D or actor.global_position.distance_to(machine.global_position) > 8.0: return _error("OUT_OF_REACH")
			var available := false
			for property in machine.get_script().get_script_property_list():
				if property.name == "switched_off" and property.type == TYPE_BOOL: available = true
			if not available: return _error("ACTION_UNSUPPORTED")
			machine.set("switched_off",payload.switched_off)
	return _ok()

func _live_frame() -> Dictionary:
	for role in ["world","field","state","tech","builds","props"]:
		if not nodes.has(role) or not is_instance_valid(nodes[role]):
			last_sync_error = "WORLD_NOT_READY"
			return {}
	last_sync_error = ""
	_join_factory_step()
	if _build_capture==null: _build_capture = load(MODULE_DIR+"/live_build_capture.gd").new()
	var buildings: Dictionary = _build_capture.capture(nodes.builds)
	if not buildings.ok:
		last_sync_error = buildings.code
		return {}
	var frame := {"state":_replicated_state(),"tech":nodes.tech.call("to_dict").duplicate(true),"heights":nodes.field.get("heights").duplicate(),"buildings":_guest_buildings.duplicate(true) if guest_mode and _guest_buildings_world==nodes.world.get_instance_id() else buildings.value,"props":nodes.props.call("to_array").duplicate(true),"belts":_read_belts()}
	if guest_mode:
		frame.held_props = _prop_module().held.duplicate(true)
		if _prop_module().initialized:
			var view: Array = _prop_module().authoritative_view(nodes.props)
			if view.size()!=frame.props.size():
				last_sync_error = "WORLD_NOT_READY"
				return {}
			frame.props = view
	else:
		var players := replication_players()
		frame.held_props = _prop_module().capture_held(nodes.props,players)
	var settings := read_shared_settings()
	if not settings.ok:
		last_sync_error = settings.code
		return {}
	frame.settings = settings.value
	if guest_mode:
		if not _guest_countdown.is_empty(): frame.countdown = _guest_countdown.duplicate()
	else:
		var countdown: Variant = _countdown_node()
		if countdown is Node and countdown.has_method("remaining"):
			frame.countdown = {"seconds":clampi(int(countdown.call("remaining")),0,86400)}
	var missions: Node = nodes.world.get("missions")
	if guest_mode:
		if not _guest_quest.is_empty(): frame.quest = _guest_quest.duplicate(true)
	elif missions!=null and missions.has_method("progress_of"):
		var id: String = frame.state.get("mission_id","")
		var index := int(frame.state.get("mission_index",0))
		frame.quest = {"index":index,"progress":missions.call("progress_of",id) if not id.is_empty() else {}}
		if missions.has_method("rows_done"):
			frame.quest.rows = clampi(int(missions.call("rows_done",index)),0,2147483647)
	if nodes.has("live"):
		if guest_mode:
			frame.loose = _loose_module().current.duplicate(true)
		else:
			var captured: Dictionary = _loose_module().capture_sources(nodes.live.get("_active"),nodes.live.get("needles"))
			if not captured.ok:
				last_sync_error = captured.code
				return {}
			frame.loose = captured.value
		if guest_mode:
			frame.held_loose = _loose_module().held.duplicate(true)
			frame.tool_loads = _tool_loads().current.duplicate(true)
		else:
			var players := replication_players()
			frame.held_loose = _loose_module().capture_holds(players)
			frame.tool_loads = _tool_loads().capture(players)
	return frame

func _loose_module() -> RefCounted:
	if _loose == null: _loose = load(MODULE_DIR+"/loose_sync.gd").new()
	if nodes.has("live") and is_instance_valid(nodes.live): _loose.use_native_visuals(nodes.live)
	return _loose

func _difference(before: Dictionary, after: Dictionary) -> Dictionary:
	var patch := {}
	for key in after:
		if before.get(key) == after[key]: continue
		if key=="held_loose" and after.get("loose") is Dictionary:
			var compact: Dictionary = load(MODULE_DIR+"/held_replica.gd").new().pack(after[key],after.loose,_loose_module().hold_frames)
			if compact.ok:
				patch.held_loose_links = compact.value
				continue
		if key=="belts" and before.get(key) is Dictionary:
			var delta: Dictionary = load(MODULE_DIR+"/belt_replica.gd").new().difference(before[key],after[key])
			if not delta.is_empty():
				patch.belts_delta = delta
				continue
		if key=="buildings" and before.get(key) is Array and before[key].size()==after[key].size():
			patch.buildings_delta = load(get_script().resource_path.get_base_dir()+"/building_replica.gd").new().difference(before[key],after[key])
			continue
		if key=="state" and before.get(key) is Dictionary and before[key].size()==after[key].size():
			var changes := {}
			for field in after[key]:
				if before[key].get(field)!=after[key][field]: changes[field] = after[key][field]
			patch.state_delta = changes
			continue
		if key=="loose" and before.get(key) is Dictionary:
			patch.loose_delta = _loose_module().difference(before[key],after[key])
			continue
		if key != "heights" or not before.get(key) is PackedFloat32Array or before[key].size() != after[key].size():
			patch[key] = after[key]
			continue
		var indices := PackedInt32Array()
		var values := PackedFloat32Array()
		for index in range(after[key].size()):
			if before[key][index] != after[key][index]:
				indices.append(index)
				values.append(after[key][index])
		patch.field = {"indices":indices,"values":values}
	return patch

func poll_host_events() -> Array[Dictionary]:
	if guest_mode: return []
	var frame := _live_frame()
	if frame.is_empty(): return []
	if _previous_frame.is_empty():
		_previous_frame = frame
		return []
	var patch := _difference(_previous_frame,frame)
	_previous_frame = frame
	return [] if patch.is_empty() else [{"kind":"native","patch":patch}]

func set_guest_mode(enabled: bool) -> Dictionary:
	if not nodes.has("saves"): return _error("CAPABILITY_MISSING")
	var has_world: bool = nodes.has("world") and is_instance_valid(nodes.world)
	if enabled:
		if has_world: _join_factory_step()
		if not guest_mode:
			_guest_save_block = nodes.saves.get("block_save")==true
			if has_world:
				_world_mode = nodes.world.process_mode
				_guest_world_block = nodes.world.get("block_save")==true
		nodes.saves.set("block_save",true)
		guest_mode = true
		if has_world:
			prepare_guest_presentation()
			nodes.world.set("block_save",true)
			nodes.world.process_mode = Node.PROCESS_MODE_DISABLED
			_hide_native_loose(true)
		if has_world and nodes.world.is_inside_tree():
			if _collision_tree==null:
				_collision_tree = nodes.world.get_tree()
				_collision_tree.node_added.connect(_guard_collision_node)
				_collision_tree.node_removed.connect(_forget_guest_collider)
			_guard_collision_branch(nodes.world)
		var prepared := _prepare_guest_field()
		if prepared.ok: load(MODULE_DIR+"/guest_field.gd").set_initial_guest_mode(true)
		return prepared
	# Restoring persistence requires the lifecycle's explicit origin restoration.
	if not _save_origin.is_empty(): return _error("GUEST_SESSION_ACTIVE")
	load(MODULE_DIR+"/guest_field.gd").set_initial_guest_mode(false)
	restore_shared_settings()
	if _guest_field!=null:
		_guest_field.restore()
		_guest_field = null
	if _guest_view!=null:
		_guest_view.restore()
		_guest_view = null
	_restore_guest_collisions()
	if has_world:
		nodes.world.process_mode = _world_mode
		nodes.world.set("block_save",_guest_world_block)
		_hide_native_loose(false)
	nodes.saves.set("block_save",_guest_save_block)
	if _loose != null: _loose.close()
	_guest_quest.clear()
	_host_hotbar.clear()
	_guest_countdown.clear()
	_guest_belts.clear()
	_guest_buildings.clear()
	_clear_guest_belt_spills()
	_guest_buildings_world = 0
	_guest_belts_ready = false
	_guest_belts_world = 0
	_belts_pending = false
	_belts_epoch += 1
	_belt_paths.clear()
	_belt_paths_world = 0
	_tool_loads().current.clear()
	_countdown_world_id = 0
	_props_replica = null
	_local_peer = 0
	_quest_world_id = 0
	_quest_index = -1
	_quest_rows = -1
	guest_mode = false
	return _ok()

func prepare_guest_presentation() -> void:
	if not nodes.has("world") or not is_instance_valid(nodes.world) or nodes.world.get("_built")!=true: return
	if guest_mode:
		if _guest_view==null: _guest_view = load(MODULE_DIR+"/guest_presentation.gd").new()
		_guest_view.configure(nodes.world)
	var intro: Variant = nodes.world.get("intro")
	if intro is Node and intro.has_method("abort"): intro.call("abort")
	# Only presentation timers run on guests; native world simulation stays off.
	for role in ["quests","mission_cue"]:
		var panel: Variant = nodes.world.get(role)
		if panel is Node: panel.process_mode = Node.PROCESS_MODE_ALWAYS

func _prepare_guest_field() -> Dictionary:
	if not nodes.has("field"): return _ok()
	if _guest_field==null:
		# A render-only boundary needs no simulation guard. A native field must
		# carry the startup hook even if a cached original changed resource path.
		if not nodes.field.has_method("_settle"): return _ok()
		if not nodes.field.has_method("ftn_set_guest_field"): return _error("CAPABILITY_MISSING")
		_guest_field = load(MODULE_DIR+"/guest_field.gd").new()
	return _guest_field.configure(nodes.field)

func _guard_collision_branch(node: Node) -> void:
	_guard_collision_node(node)
	for child in node.get_children(): _guard_collision_branch(child)

func _guard_collision_node(node: Node) -> void:
	if not guest_mode or not nodes.has("world") or not is_instance_valid(nodes.world): return
	if not (node is StaticBody3D or node==nodes.get("player")): return
	if not nodes.world.is_ancestor_of(node): return
	var body: CollisionObject3D = node
	var key := body.get_instance_id()
	if not _guest_colliders.has(key): _guest_colliders[key] = {"body":weakref(body),"mode":body.disable_mode}
	body.disable_mode = CollisionObject3D.DISABLE_MODE_KEEP_ACTIVE

func _forget_guest_collider(node: Node) -> void:
	var key := node.get_instance_id()
	if not _guest_colliders.has(key): return
	node.set("disable_mode",_guest_colliders[key].mode)
	_guest_colliders.erase(key)

func _restore_guest_collisions() -> void:
	if is_instance_valid(_collision_tree):
		if _collision_tree.node_added.is_connected(_guard_collision_node): _collision_tree.node_added.disconnect(_guard_collision_node)
		if _collision_tree.node_removed.is_connected(_forget_guest_collider): _collision_tree.node_removed.disconnect(_forget_guest_collider)
	_collision_tree = null
	for record in _guest_colliders.values():
		var body: Variant = record.body.get_ref()
		if is_instance_valid(body): body.set("disable_mode",record.mode)
	_guest_colliders.clear()

func restore_guest_world(state: Dictionary, session_id: String) -> Dictionary:
	var protocol: RefCounted = load(MODULE_DIR+"/protocol.gd").new()
	if not protocol.valid_id(session_id) or not _snapshot_valid(state): return _error("SNAPSHOT_INVALID")
	if _closing_guest: return _error("GUEST_SESSION_BUSY")
	if not nodes.has("saves"): return _error("CAPABILITY_MISSING")
	var saves: Node = nodes.saves
	var tree: SceneTree = saves.get_tree()
	_restore_epoch += 1
	var epoch := _restore_epoch
	if _save_origin.is_empty():
		if saves.has_method("finish_write"): saves.call("finish_write")
		_save_origin = {"directory":saves.call("save_dir"),"slot":saves.get("current_slot"),"block":saves.get("block_save")}
		for property in saves.get_property_list():
			var name := String(property.name)
			if name in SAVE_MODE_FIELDS: _save_origin[name] = saves.get(name)
	var guarded := set_guest_mode(true)
	if not guarded.ok: return guarded
	var directory := "user://ftn_coop/sessions/" + session_id
	if not _guest_directory.is_empty() and _guest_directory!=directory: return _error("GUEST_SESSION_BUSY")
	_guest_directory = directory
	saves.call("use_scratch_dir",directory)
	var path: String = saves.call("slot_path",1)
	if not path.begins_with(directory+"/"): return _error("GUEST_ISOLATION_FAILED")
	if saves.call("write_file",path,state) != true: return _error("SAVE_FAILED")
	_host_hotbar.clear()
	saves.call("begin_load",1)
	tree.paused = false
	var scene_path := _main_scene_path()
	if tree.change_scene_to_file(scene_path) != OK: return _error("NATIVE_RELOAD_FAILED")
	var deadline := Time.get_ticks_msec()+120000
	while Time.get_ticks_msec() < deadline:
		await tree.process_frame
		if epoch!=_restore_epoch: return _error("GUEST_LOAD_CANCELED")
		var current: Node = tree.current_scene
		if current != null and current.scene_file_path == scene_path and bool(current.get("_built")):
			bind(tree.root)
			return set_guest_mode(true)
	return _error("NATIVE_RELOAD_TIMEOUT")

func cancel_guest_restore() -> void:
	_restore_epoch += 1

func _main_scene_path() -> String: return "res://scenes/main.tscn"
func _menu_scene_path() -> String: return "res://scenes/main_menu.tscn"

func close_guest_world() -> Dictionary:
	cancel_guest_restore()
	if _closing_guest: return _error("GUEST_SESSION_BUSY")
	if _save_origin.is_empty():
		restore_shared_settings()
		if guest_mode: set_guest_mode(false)
		return _clear_guest_directory()
	_closing_guest = true
	var saves: Node = nodes.saves
	var tree: SceneTree = saves.get_tree()
	saves.set("block_save",true)
	# Keep native construction intact while its data remains isolated. Its
	# canceled completion cannot make the network session playable again.
	var deadline := Time.get_ticks_msec()+120000
	while Time.get_ticks_msec()<deadline:
		await tree.process_frame
		var current: Node = tree.current_scene
		if current==null: continue
		if current.scene_file_path!=_main_scene_path() or current.get("_built")==true: break
	if tree.current_scene==null or (tree.current_scene.scene_file_path==_main_scene_path() and tree.current_scene.get("_built")!=true):
		_closing_guest = false
		return _error("GUEST_CLOSE_FAILED")
	if tree.current_scene.scene_file_path==_main_scene_path(): tree.current_scene.set("block_save",true)
	var departure := PackedScene.new()
	var empty := Node.new()
	empty.name = "FtnCoopDeparture"
	departure.pack(empty)
	empty.free()
	if tree.change_scene_to_packed(departure)!=OK:
		_closing_guest = false
		return _error("GUEST_CLOSE_FAILED")
	await tree.scene_changed
	# The old world is gone before the original files become writable. The
	# native menu must then be built against the original directory.
	if saves.has_method("finish_write"): saves.call("finish_write")
	saves.call("_clear_pending")
	saves.call("use_scratch_dir",_save_origin.directory)
	saves.set("current_slot",_save_origin.slot)
	for field in SAVE_MODE_FIELDS:
		if _save_origin.has(field): saves.set(field,_save_origin[field])
	var original_block: bool = _save_origin.block
	_save_origin.clear()
	set_guest_mode(false)
	saves.set("block_save",original_block)
	tree.paused = false
	if tree.change_scene_to_file(_menu_scene_path())!=OK:
		_closing_guest = false
		return _error("GUEST_CLOSE_FAILED")
	await tree.scene_changed
	bind(tree.root)
	_previous_frame.clear()
	_closing_guest = false
	return _clear_guest_directory()

func _clear_guest_directory() -> Dictionary:
	if _guest_directory.is_empty(): return _ok()
	var root := "user://ftn_coop/sessions/"
	var id := _guest_directory.trim_prefix(root)
	var protocol: RefCounted = load(MODULE_DIR+"/protocol.gd").new()
	if _guest_directory!=root+id or not protocol.valid_id(id): return _error("GUEST_CLEANUP_FAILED")
	# This native storage is flat. Never traverse unexpected directories or links.
	for pair in [["user://","ftn_coop"],["user://ftn_coop","sessions"],[root,id]]:
		var parent := DirAccess.open(pair[0])
		if parent!=null and parent.is_link(pair[1]): return _error("GUEST_CLEANUP_FAILED")
	var absolute := ProjectSettings.globalize_path(_guest_directory).simplify_path()
	if absolute.get_base_dir()!=ProjectSettings.globalize_path(root).simplify_path().trim_suffix("/"): return _error("GUEST_CLEANUP_FAILED")
	if DirAccess.dir_exists_absolute(absolute):
		var directory := DirAccess.open(absolute)
		if directory==null: return _error("GUEST_CLEANUP_FAILED")
		directory.include_hidden = true
		if not directory.get_directories().is_empty(): return _error("GUEST_CLEANUP_FAILED")
		var files := directory.get_files()
		if files.size()>128: return _error("GUEST_CLEANUP_FAILED")
		for file in files:
			if directory.is_link(file): return _error("GUEST_CLEANUP_FAILED")
		for file in files:
			if DirAccess.remove_absolute(absolute.path_join(file))!=OK: return _error("GUEST_CLEANUP_FAILED")
		directory = null
		if DirAccess.remove_absolute(absolute)!=OK: return _error("GUEST_CLEANUP_FAILED")
	_guest_directory = ""
	return _ok()

func _snapshot_valid(state: Dictionary) -> bool:
	for key in ["version","state","heights","player","buildings","props","belts","tech","cell","extent"]:
		if not state.has(key): return false
	if not state.heights is PackedFloat32Array or state.heights.is_empty() or state.heights.size() > 2097152: return false
	if not state.state is Dictionary or not state.tech is Dictionary or not state.belts is Dictionary or not state.player is Transform3D: return false
	if not state.buildings is Array or state.buildings.size() > 32768 or not state.props is Array or state.props.size() > 65536: return false
	if typeof(state.version) != TYPE_INT or state.version < 1 or state.version > 100: return false
	for key in ["cell","extent"]:
		if typeof(state[key]) not in [TYPE_FLOAT,TYPE_INT] or not is_finite(float(state[key])): return false
	if state.cell < 0.025 or state.cell > 8.0 or state.extent < 0.5 or state.extent > 512.0: return false
	var diameter := ceili(2.0*float(state.extent)/float(state.cell))+1
	if diameter*diameter > 2097152 or state.heights.size()!=diameter*diameter: return false
	for height in state.heights:
		if not is_finite(height) or absf(height)>8192.0: return false
	var data := state.duplicate()
	data.erase("buildings")
	return _snapshot_records_valid(state) and _safe_native_data(data,0)

func _snapshot_records_valid(state: Dictionary) -> bool:
	# Validate before either native loader sees the data, including offline
	# imports and recovery candidates. Autoload schemas exist before the world.
	for role in ["state","tech"]:
		if not nodes.has(role) or not nodes[role].has_method("to_dict"): return false
		var template: Dictionary = nodes[role].call("to_dict")
		if template.is_empty() or state[role].size()!=template.size(): return false
		for key in template:
			if not state[role].has(key) or typeof(state[role][key])!=typeof(template[key]): return false
	for row in state.props:
		if not row is Dictionary or not row.get("id") is String or row.id.is_empty() or row.id.length()>128 or not row.get("state") is Dictionary or not row.get("xform") is Transform3D: return false
	var checked_strings := {}
	for row in state.buildings:
		if not row is Dictionary or not row.get("type") is String or row.type.is_empty() or row.type.length()>128: return false
		if row.type!="fixture" and row.type not in BUILD_METADATA:
			if row.has("position"):
				if not row.position is Vector3: return false
			elif not row.get("a") is Vector3 or not row.get("b") is Vector3: return false
		if not _safe_building_record(row,2,checked_strings): return false
		for key in ["a","b","seat","drop","zone"]:
			if row.has(key) and not row[key] is Vector3: return false
		for key in ["yaw","pitch","rise","paid","fuel","rate","resume","port_r","port_reach","zone_r"]:
			if row.has(key) and typeof(row[key]) not in [TYPE_INT,TYPE_FLOAT]: return false
	for key in state.belts:
		if key not in ["paths","lifts","stairs"] or not state.belts[key] is Array or state.belts[key].size()>32768: return false
		for row in state.belts[key]:
			if not row is Dictionary or row.is_empty(): return false
			if key=="paths" and (not row.get("a") is Vector3 or not row.get("b") is Vector3 or not row.get("records") is Array): return false
			if row.has("records"):
				if not row.records is Array or row.records.size()>65536: return false
				for cargo in row.records:
					if not cargo is Dictionary: return false
					for field in ["kind","strands","needle"]:
						if typeof(cargo.get(field))!=TYPE_INT: return false
					for field in ["reach","side","lift","s","speed"]:
						if typeof(cargo.get(field)) not in [TYPE_INT,TYPE_FLOAT]: return false
					if not cargo.get("state") is Dictionary or not cargo.get("xform") is Transform3D: return false
	return true

func apply_confirmed_event(event: Dictionary) -> Dictionary:
	if not guest_mode: return _error("HOST_ONLY")
	if not event.get("patch") is Dictionary or not _patch_valid(event.patch): return _error("SNAPSHOT_INVALID")
	var patch: Dictionary = event.patch
	var timings := {}
	var stamp := Time.get_ticks_usec()
	# Validate the whole update first; the guest world cannot simulate meanwhile.
	if patch.has("settings"):
		var settings := apply_shared_settings(patch.settings)
		if not settings.ok: return settings
	if patch.has("state"):
		_apply_guest_state(patch.state)
	elif patch.has("state_delta"):
		var state := _replicated_state()
		state.merge(patch.state_delta,true)
		_apply_guest_state(state)
	if patch.has("quest"):
		_guest_quest = patch.quest.duplicate(true)
		_refresh_guest_quests(nodes.state.call("to_dict"))
	if patch.has("countdown"): _apply_countdown(patch.countdown)
	if patch.has("tech"): apply_guest_technology(patch.tech)
	timings.state_and_ui = Time.get_ticks_usec()-stamp
	stamp = Time.get_ticks_usec()
	var moved := PackedInt32Array()
	if patch.has("heights"):
		var previous: PackedFloat32Array = nodes.field.get("heights")
		for index in range(patch.heights.size()):
			if previous[index]!=patch.heights[index]: moved.append(index)
		nodes.field.set("heights",patch.heights.duplicate())
	elif patch.has("field"):
		var heights: PackedFloat32Array = nodes.field.get("heights")
		for index in range(patch.field.indices.size()): heights[patch.field.indices[index]] = patch.field.values[index]
		nodes.field.set("heights",heights)
		moved = patch.field.indices
	if not moved.is_empty():
		nodes.field.call("_dirty_moved",moved)
		nodes.field.call("_flush_dirty")
	timings.field = Time.get_ticks_usec()-stamp
	stamp = Time.get_ticks_usec()
	if patch.has("buildings"):
		var restored_builds: Dictionary = apply_guest_buildings(patch.buildings)
		if not restored_builds.ok: return restored_builds
	elif patch.has("buildings_delta"):
		var expanded: Dictionary = load(get_script().resource_path.get_base_dir()+"/building_replica.gd").new().expand(_guest_buildings,patch.buildings_delta)
		var restored_builds: Dictionary = apply_guest_buildings(expanded.value)
		if not restored_builds.ok: return restored_builds
	timings.buildings = Time.get_ticks_usec()-stamp
	stamp = Time.get_ticks_usec()
	if patch.has("props"):
		_prop_module().apply_records(nodes.props,patch.props)
	if patch.has("held_props"): _prop_module().accept_held(nodes.props,patch.held_props)
	timings.props = Time.get_ticks_usec()-stamp
	stamp = Time.get_ticks_usec()
	if patch.has("belts"):
		_guest_belts = patch.belts.duplicate(true)
		_guest_belts_ready = true
		_guest_belts_world = nodes.world.get_instance_id()
	elif patch.has("belts_delta"):
		_guest_belts = load(MODULE_DIR+"/belt_replica.gd").new().expand(_guest_belts,patch.belts_delta).value
	if _guest_belts_ready and (patch.has("belts") or patch.has("belts_delta") or patch.has("buildings") or patch.has("buildings_delta")): _queue_belt_render()
	if patch.has("loose"):
		_hide_native_loose(true)
		var loose_result: Dictionary = _loose_module().apply(patch.loose,nodes.world.get_tree().root)
		if not loose_result.ok: return loose_result
	elif patch.has("loose_delta"):
		_hide_native_loose(true)
		var loose_result: Dictionary = _loose_module().apply_delta(patch.loose_delta,nodes.world.get_tree().root)
		if not loose_result.ok: return loose_result
	if patch.has("held_loose"): _loose_module().accept_holds(patch.held_loose)
	elif patch.has("held_loose_links"):
		var holds: Dictionary = load(MODULE_DIR+"/held_replica.gd").new().expand(patch.held_loose_links,_loose_module().current)
		if not holds.ok: return _error("SNAPSHOT_INVALID")
		_loose_module().accept_holds(holds.value)
	if patch.has("tool_loads"): _tool_loads().accept(patch.tool_loads)
	if event.get("actor")==_local_peer:
		if event.get("kind")=="blueprint_place" and event.get("blueprint_id") is String:
			load(MODULE_DIR+"/guest_blueprints.gd").new().confirm_placement(local_player_body(),event.blueprint_id)
		if event.get("kind")=="item_interact" and event.get("forcetron") is Dictionary:
			_apply_forcetron_state(event.forcetron)
	timings.cargo_and_loose = Time.get_ticks_usec()-stamp
	last_apply_timings = timings
	return _ok()

func _apply_forcetron_state(value: Dictionary) -> void:
	var reach: Variant = value.get("reach")
	var filter: Variant = value.get("filter")
	if typeof(reach)!=TYPE_INT or reach<0 or reach>2 or not filter is String or filter.length()>64: return
	var player := local_player_body()
	if player==null: return
	var tool: Node = player.get("forcetron")
	if not is_instance_valid(tool): return
	tool.set("reach",reach)
	tool.set("only_kind",filter)
	if player.get("current_tool")==GameBindings.FORCETRON_TOOL:
		tool.call("_paint_mode")
		tool.call("_tell_strip",false)

func apply_guest_buildings(records: Array) -> Dictionary:
	var world_id: int = nodes.world.get_instance_id()
	if _guest_buildings_world!=world_id:
		if _build_capture==null: _build_capture = load(get_script().resource_path.get_base_dir()+"/live_build_capture.gd").new()
		var current: Dictionary = _build_capture.capture(nodes.builds)
		if not current.ok: return current
		_guest_buildings = current.value
		_guest_buildings_world = world_id
	if _guest_buildings==records: return _ok()
	var replica: RefCounted = load(get_script().resource_path.get_base_dir()+"/building_replica.gd").new()
	if replica.layout(_guest_buildings)==replica.layout(records) and replica.update(nodes.builds,_guest_buildings,records):
		_guest_buildings = records.duplicate(true)
		return _ok()
	_clear_belt_records()
	_belt_paths.clear()
	_belt_paths_world = 0
	nodes.builds.call("clear")
	var slice := int(nodes.builds.get("restore_slice_usec"))
	nodes.builds.set("restore_slice_usec",0)
	nodes.builds.call("from_array",records)
	nodes.builds.set("restore_slice_usec",slice)
	if nodes.builds.has_method("_rewire_now"): nodes.builds.call("_rewire_now")
	_guest_buildings = records.duplicate(true)
	return _ok()

func apply_guest_technology(values: Dictionary) -> void:
	# Native technology restoration rebuilds dependent machinery. The scene
	# loader already restored the baseline, and catch-up often repeats it.
	if nodes.tech.call("to_dict")==values: return
	nodes.tech.call("from_dict",values,false)

func _countdown_node() -> Variant:
	if not nodes.has("world") or not is_instance_valid(nodes.world): return null
	var door: Variant = nodes.world.get("bay_door")
	return door.get("countdown") if door is Node and is_instance_valid(door) else null

func _apply_countdown(value: Dictionary) -> void:
	var countdown: Variant = _countdown_node()
	if not countdown is Node or not countdown.get("_lit") is MeshInstance3D: return
	if _guest_countdown==value and _countdown_world_id==countdown.get_instance_id(): return
	# Draw with the game's own digits. Its refresh/tick also reads and advances
	# the personal Profile countdown, which must remain independent on guests.
	var text: String = countdown.call("format_clock",value.seconds)
	countdown.get("_lit").mesh = countdown.call("_mesh",countdown.call("_on_for",text))
	countdown.set("_shown",value.seconds)
	_guest_countdown = value.duplicate()
	_countdown_world_id = countdown.get_instance_id()

func _replicated_state() -> Dictionary:
	var state: Dictionary = nodes.state.call("to_dict").duplicate(true)
	if guest_mode: state.merge(_host_hotbar.duplicate(true),true)
	return state

func _apply_guest_state(authoritative: Dictionary) -> void:
	var state: Node = nodes.state
	var before: Dictionary = state.call("to_dict").duplicate(true)
	var blocked := state.is_blocking_signals()
	# The offline loader broadcasts a full collection/UI reset. Doing that on
	# every clock or money update stalls the frame and rebuilds unrelated UI.
	state.set_block_signals(true)
	var has_pages := authoritative.has("hotbar_page") and state.has_method("set_hotbar_page")
	if has_pages:
		_host_hotbar.clear()
		for field in HOTBAR_FIELDS:
			if authoritative.has(field): _host_hotbar[field] = authoritative[field]
		_host_hotbar = _host_hotbar.duplicate(true)
	state.call("from_dict",authoritative)
	var displayed := authoritative
	if has_pages and before.get("hotbar_page",0)!=authoritative.hotbar_page:
		state.call("set_hotbar_page",before.get("hotbar_page",0))
		displayed = state.call("to_dict")
	for field in ["jetpack_fuel","money_peak"]:
		if authoritative.has(field): state.set(field,authoritative[field])
	state.set_block_signals(blocked)
	if not blocked:
		_emit_guest_depot_changes(state,before.get("depot_stock",{}),displayed.get("depot_stock",{}))
		var updates := [
			["money_changed",["money"],[authoritative.get("money",0.0)]],
			["debt_changed",["debt"],[authoritative.get("debt",0.0)]],
			["hay_changed",["hay_total","hay_dug","hay_returned"],[authoritative.get("hay_total",0.0),authoritative.get("hay_dug",0.0)]],
			["hay_sold_changed",["hay_sold"],[authoritative.get("hay_sold",0.0)]],
			["best_combo_changed",["best_combo"],[authoritative.get("best_combo",0)]],
			["collection_loaded",["needle_positions","needle_taken","needle_type","discovered","needle_stock","needles_by_type","needle_out","needle_loose","needle_loose_at","needle_loose_on","needle_sheet_read","needles_found"],[]],
			["hotbar_changed",["hotbar","hotbar_pages","hotbar_page","recent_builds","fresh_builds","fresh_since"],[]],
			["tools_changed",["owned_tools"],[]],
			["gifts_changed",["gifts","gifts_given","gift_card_due","missions_paid"],[]],
			["contract_pin_changed",["contract_pinned"],[authoritative.get("contract_pinned",false)]],
			["contracts_changed",["contract_index","contract_delivered","contracts_done","contract_parts","contract_truck_here","loads_paid"],[]],
			["depot_changed",["depot_stock","depot_no_drones"],[]],
			["buyers_changed",["buyers"],[]],
			["case_goal_changed",["case_goal"],[authoritative.get("case_goal",0)]],
		]
		for update in updates:
			if not state.has_signal(update[0]): continue
			for key in update[1]:
				if before.get(key)!=displayed.get(key):
					state.callv("emit_signal",[update[0]]+update[2])
					break
	_refresh_guest_quests(authoritative)

func _emit_guest_depot_changes(state: Node, previous: Variant, current: Variant) -> void:
	if previous==current or not previous is Dictionary or not current is Dictionary: return
	if not state.has_signal("depot_kind_changed"): return
	# V18.6 refreshes native depot consumers by item before the general update.
	for id in previous.merged(current):
		if id is String and previous.get(id,0)!=current.get(id,0):
			state.emit_signal("depot_kind_changed",id)

func _refresh_guest_quests(authoritative: Dictionary) -> void:
	if not nodes.has("world") or not authoritative.has("mission_index"): return
	var world: Node = nodes.world
	var panels := [world.get("quests"),world.get("mission_cue")]
	var index: int = authoritative.mission_index
	var changed := world.get_instance_id()!=_quest_world_id or index!=_quest_index
	var rows: int = _guest_quest.get("rows",-1) if _guest_quest.get("index")==index else -1
	for panel in panels:
		if not panel is Node or not panel.has_method("show_step"): continue
		var stale: bool = panel==panels[0] and typeof(panel.get("_shown"))==TYPE_INT and panel.get("_shown")!=index
		if not changed and not stale: continue
		# Native completion timers cannot expire while guest simulation is disabled.
		# Replace their obsolete display with the host's current lesson.
		for timer in ["_hold","_farewell_left"]:
			if typeof(panel.get(timer))==TYPE_FLOAT: panel.set(timer,0.0)
		panel.call("show_step",index)
	_quest_world_id = world.get_instance_id()
	_quest_index = index
	if rows>=0 and (changed or rows!=_quest_rows):
		for panel in panels:
			if panel is Node and panel.has_method("show_rows"): panel.call("show_rows",index,rows)
	_quest_rows = rows
	var director: Node = world.get("missions")
	var id: String = authoritative.get("mission_id","")
	if director==null or not director.has_method("progress_of") or id.is_empty(): return
	var progress: Dictionary = _guest_quest.progress if _guest_quest.get("index")==index else director.call("progress_of",id)
	for panel in panels:
		if panel is Node and panel.has_method("show_progress"): panel.call("show_progress",progress)

func _hide_native_loose(hidden: bool) -> void:
	if not nodes.has("live"): return
	if nodes.live is Node3D: nodes.live.visible = not hidden
	var mmi: Variant = nodes.live.get("_mmi")
	if mmi is Node3D: mmi.visible = not hidden
	for body in nodes.live.get("needles"):
		if is_instance_valid(body) and body is Node3D: body.visible = not hidden

func pump_guest_visuals() -> void:
	if not guest_mode or not nodes.has("field"): return
	if nodes.has("player"):
		if nodes.player.has_method("_sync_hands"): nodes.player.call("_sync_hands")
		var tool_index: Variant = nodes.player.get("current_tool")
		if tool_index in [1,2]:
			var tool: Variant = nodes.player.get("shovel" if tool_index==1 else "pitchfork")
			if tool is Node and tool.has_method("_update_visual_pose"): tool.call("_update_visual_pose")
		if nodes.has("world"):
			var hud: Variant = nodes.world.get("hud")
			var bar: Variant = hud.get("_hotkey_bar") if hud is Node else null
			if bar is Node and bar.has_method("_process"): bar.call("_process",0.0)
		var camera: Variant = nodes.player.get("camera")
		if nodes.has("props") and camera is Camera3D and _props_replica!=null:
			_props_replica.follow_local(nodes.props,_local_peer,camera.global_transform)
		if camera is Camera3D and camera.is_inside_tree():
			var eye: Vector3 = camera.global_position
			if _guest_view!=null: _guest_view.pump(eye)
			if nodes.field.has_method("tick_lod"): nodes.field.call("tick_lod",eye)
			if nodes.has("world"):
				var detail: Variant = nodes.world.get("detail")
				if detail is Node and detail.has_method("tick"): detail.call("tick",eye)
		if _loose!=null: _loose.follow_local(_local_peer,nodes.player)
	if _guest_field!=null: _guest_field.pump(nodes.field.get_process_delta_time())

func _patch_valid(patch: Dictionary) -> bool:
	# Cross-field checks below must never depend on wire dictionary order.
	if patch.has("state") and not patch.state is Dictionary: return false
	if patch.has("state_delta") and (not patch.state_delta is Dictionary or patch.has("state")): return false
	if patch.has("loose") and not patch.loose is Dictionary: return false
	if patch.has("loose_delta") and (not patch.loose_delta is Dictionary or patch.has("loose")): return false
	if patch.has("held_loose_links") and patch.has("held_loose"): return false
	if patch.has("props") and not patch.props is Array: return false
	if patch.has("belts_delta"):
		if patch.has("belts") or not _guest_belts_ready or not nodes.has("world") or _guest_belts_world!=nodes.world.get_instance_id(): return false
		if not load(MODULE_DIR+"/belt_replica.gd").new().expand(_guest_belts,patch.belts_delta).ok: return false
	if patch.has("buildings_delta"):
		if patch.has("buildings") or not nodes.has("world") or _guest_buildings_world!=nodes.world.get_instance_id(): return false
		if not load(get_script().resource_path.get_base_dir()+"/building_replica.gd").new().expand(_guest_buildings,patch.buildings_delta).ok: return false
	# Quest text is display-only, so separators such as "3 / 5" are safe.
	# It never enters a native resource or save loader.
	var native := patch.duplicate()
	native.erase("quest")
	native.erase("buildings")
	native.erase("buildings_delta")
	if not _safe_native_data(native,0): return false
	var building_strings := {}
	if patch.has("buildings_delta"):
		for row in patch.buildings_delta.rows:
			if not _safe_building_record(row.record,4,building_strings): return false
	for key in patch:
		if key not in ["state","state_delta","tech","heights","field","buildings","buildings_delta","props","held_props","belts","belts_delta","loose","loose_delta","held_loose","held_loose_links","tool_loads","settings","quest","countdown"]: return false
		var role: String = {"state":"state","state_delta":"state","tech":"tech","heights":"field","field":"field","buildings":"builds","buildings_delta":"builds","props":"props","held_props":"props","belts":"world","belts_delta":"world","loose":"world","loose_delta":"world","held_loose":"world","held_loose_links":"world","tool_loads":"state","settings":"cfg","quest":"world","countdown":"world"}[key]
		if not nodes.has(role): return false
		if key=="countdown":
			if not patch[key] is Dictionary or patch[key].size()!=1 or typeof(patch[key].get("seconds"))!=TYPE_INT or patch[key].seconds<0 or patch[key].seconds>86400: return false
		if key=="quest":
			var quest: Variant = patch[key]
			if not quest is Dictionary or quest.size()!=(3 if quest.has("rows") else 2) or typeof(quest.get("index"))!=TYPE_INT or quest.index<0 or quest.index>100000 or not quest.get("progress") is Dictionary: return false
			if quest.has("rows") and (typeof(quest.rows)!=TYPE_INT or quest.rows<0 or quest.rows>2147483647): return false
			var progress: Dictionary = quest.progress
			if not progress.is_empty():
				if progress.size()!=3 or not progress.get("text") is String or progress.text.length()>256: return false
				for name in ["have","need"]:
					if typeof(progress.get(name)) not in [TYPE_FLOAT,TYPE_INT] or not is_finite(float(progress[name])) or absf(float(progress[name]))>1.0e15: return false
			if patch.has("state") and quest.index!=patch.state.get("mission_index"): return false
			if patch.has("state_delta") and quest.index!=patch.state_delta.get("mission_index",nodes.state.call("to_dict").get("mission_index")): return false
		if key=="settings" and not _settings().validate(patch[key]).ok: return false
		if key in ["state","state_delta","tech"]:
			if not patch[key] is Dictionary: return false
			var template: Dictionary = nodes[role].call("to_dict")
			if key!="state_delta" and patch[key].size() != template.size(): return false
			for name in patch[key]:
				if not template.has(name) or typeof(patch[key][name]) != typeof(template[name]): return false
		if key in ["heights","field"]:
			var heights: PackedFloat32Array = nodes.field.get("heights")
			if key == "heights":
				if not patch[key] is PackedFloat32Array or patch[key].size() != heights.size(): return false
				for value in patch[key]:
					if not is_finite(value) or absf(value) > 8192.0: return false
			else:
				if not patch.field is Dictionary or not patch.field.get("indices") is PackedInt32Array or not patch.field.get("values") is PackedFloat32Array: return false
				if patch.field.indices.size() != patch.field.values.size() or patch.field.indices.size() > heights.size(): return false
				var previous := -1
				for index in range(patch.field.indices.size()):
					var vertex: int = patch.field.indices[index]
					if vertex <= previous or vertex >= heights.size() or not is_finite(patch.field.values[index]) or absf(patch.field.values[index]) > 8192.0: return false
					previous = vertex
		if key in ["buildings","props"]:
			if not patch[key] is Array or patch[key].size() > 32768: return false
			for record in patch[key]:
				if not record is Dictionary: return false
				if key=="buildings" and not _safe_building_record(record,2,building_strings): return false
				if key=="props" and (not record.get("id") is String or not record.get("state") is Dictionary or not record.get("xform") is Transform3D): return false
		if key=="held_props":
			var records: Array = patch.props if patch.has("props") else nodes.props.call("to_array")
			if not _prop_module().validate_held(patch[key],records.size()): return false
		if key == "belts" and (not patch.belts is Dictionary or not nodes.has("saves")): return false
		if key == "loose" and (not patch.loose is Dictionary or not _loose_module().validate(patch.loose)): return false
		if key == "loose_delta" and not _loose_module().validate_delta(patch.loose_delta): return false
		if key == "tool_loads" and not _tool_loads().validate(patch.tool_loads): return false
		if key == "held_loose_links":
			var source: Dictionary = patch.get("loose",_loose_module().current)
			if patch.has("loose_delta"):
				var merged: Dictionary = _loose_module().merge_delta(patch.loose_delta)
				if not merged.ok: return false
				source = merged.value
			if not load(MODULE_DIR+"/held_replica.gd").new().expand(patch.held_loose_links,source).ok: return false
		if key == "held_loose":
			var loose: Variant = patch.get("loose",_loose_module().current)
			if patch.has("loose_delta"):
				if not patch.loose_delta is Dictionary: return false
				if not _loose_module().validate_delta(patch.loose_delta): return false
				loose = {"ids":_loose_module().next_ids(patch.loose_delta)}
			if not loose is Dictionary or not loose.get("ids") is PackedInt32Array or not _loose_module().validate_holds(patch.held_loose,loose.ids): return false
	# Local calls and tests receive the same object-free data restrictions as wire data.
	var codec: RefCounted = load(get_script().resource_path.get_base_dir()+"/value_codec.gd").new()
	return codec.encode(patch,64*1024*1024).ok

func _safe_building_record(row: Dictionary, depth: int, checked_strings: Dictionary) -> bool:
	var data := row
	match row.get("type"):
		"power_tags", "splitter_routes":
			var names: Variant = row.get("names")
			if not names is Array and not names is PackedStringArray: return false
			if names.size()!=8: return false
			for label in names:
				if not _safe_display_text(label,32): return false
			data = row.duplicate()
			data.erase("names")
		"power_plugs":
			if not row.get("pins") is Array or not row.get("off") is Array: return false
			for pin in row.pins:
				if not pin is Array or pin.size()!=2 or not pin[0] is Vector3 or not pin[1] is Vector3: return false
			for at in row.off:
				if not at is Vector3: return false
		"power_pole":
			if row.has("hand") and not row.hand is bool: return false
			if row.has("line_name"):
				if not _safe_display_text(row.line_name,128): return false
				data = row.duplicate()
				data.erase("line_name")
	if row.get("type")=="blueprint_groups":
		if row.size()!=2 or not row.get("groups") is Array or row.groups.size()>32768: return false
		data = {"type":row.type,"groups":[]}
		for group in row.groups:
			if not group is Dictionary or not _safe_display_text(group.get("name"),128): return false
			if not group.get("id") is int or not group.get("bp") is String or not group.get("at") is Vector3 or not group.get("mk") is int or not group.get("members") is Array: return false
			for member in group.members:
				if not member is Array or member.size()!=2 or not member[0] is String or not member[1] is Vector3: return false
			var fields: Dictionary = group.duplicate()
			fields.erase("name")
			data.groups.append(fields)
	if row.get("type")=="fixture":
		var kind: Variant = row.get("kind")
		var params: Variant = row.get("p")
		if not kind is String or kind.is_empty() or kind.length()>128 or not params is Dictionary or not params.get("at") is Vector3: return false
		if kind in ["sign","yard_sign"] and params.has("text"):
			# The native sign's text is rendered as a label. Keep the usual
			# resource-path checks on its icon, type, and every other field.
			var text: Variant = params.text
			if not text is String or text.length()>1024 or text.to_utf8_buffer().has(0): return false
			data = row.duplicate()
			data.p = params.duplicate()
			data.p.erase("text")
	return _safe_native_data(data,depth,checked_strings)

func _safe_display_text(value: Variant, limit: int) -> bool:
	return value is String and value.length()<=limit and not value.to_utf8_buffer().has(0)

func _safe_native_data(value: Variant, depth: int, checked_strings: Dictionary={}) -> bool:
	if depth > 32: return false
	if depth==0: checked_strings = {}
	match typeof(value):
		TYPE_STRING, TYPE_STRING_NAME:
			var text := String(value).to_lower()
			if checked_strings.has(text): return true
			if text.contains("/") or text.contains("\\") or text.begins_with("..") or (text.length()>1 and text[1]==":"): return false
			for suffix in [".gd",".tscn",".tres",".res",".pck"]:
				if text.ends_with(suffix): return false
			if checked_strings.size()<4096: checked_strings[text] = true
		TYPE_FLOAT: return is_finite(value)
		TYPE_VECTOR2, TYPE_VECTOR3, TYPE_VECTOR4: return value.is_finite()
		TYPE_TRANSFORM3D: return value.origin.is_finite() and value.basis.x.is_finite() and value.basis.y.is_finite() and value.basis.z.is_finite()
		TYPE_BASIS: return value.x.is_finite() and value.y.is_finite() and value.z.is_finite()
		TYPE_COLOR: return is_finite(value.r) and is_finite(value.g) and is_finite(value.b) and is_finite(value.a)
		TYPE_DICTIONARY:
			if value.size()>131072: return false
			for key in value:
				if not _safe_native_data(key,depth+1,checked_strings) or not _safe_native_data(value[key],depth+1,checked_strings): return false
		TYPE_ARRAY, TYPE_PACKED_STRING_ARRAY, TYPE_PACKED_FLOAT32_ARRAY, TYPE_PACKED_FLOAT64_ARRAY, TYPE_PACKED_VECTOR2_ARRAY, TYPE_PACKED_VECTOR3_ARRAY, TYPE_PACKED_VECTOR4_ARRAY, TYPE_PACKED_COLOR_ARRAY:
			if value.size()>2097152: return false
			for item in value:
				if not _safe_native_data(item,depth+1,checked_strings): return false
		TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_VECTOR2I, TYPE_VECTOR3I, TYPE_PACKED_BYTE_ARRAY, TYPE_PACKED_INT32_ARRAY, TYPE_PACKED_INT64_ARRAY: pass
		_: return false
	return true

func _error(code: String) -> Dictionary:
	return {"ok":false,"code":code,"value":null}

func _ok(value: Variant = null) -> Dictionary:
	return {"ok":true,"code":"OK","value":value}
