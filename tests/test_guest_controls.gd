extends RefCounted

class BuildStepper extends Node:
	var steps := 0
	var placed := 0
	var _state := 0
	var _anchor := Vector3.ZERO
	var _ug_anchor_away := Vector3.ZERO
	var target: Node3D
	func dismantle_target() -> Node3D: return target
	func dismantle(_target: Node3D, _one: bool) -> void: placed += 1
	func _frame(_delta: float) -> void: pass
	func status() -> Dictionary: return {"ok":true}
	func primary() -> void:
		steps += 1
		if steps==2: placed += 1

class Player extends CharacterBody3D:
	var current_tool := 0
	var build_id := ""
	var build := BuildStepper.new()
	func _init() -> void: add_child(build)
	func is_tool_unlocked(tool: int) -> bool: return tool in [0,1,9]
	func _set_tool(tool: int, _forced: bool) -> void: current_tool = tool
	func equip_build(id: String) -> void:
		if id=="cabinet":
			build_id = id
			current_tool = 9
			build.steps = 0
	func set_look(yaw: float, _pitch: float) -> void: rotation.y = yaw

class CataloguePanel extends Node:
	var _tiles := {"cabinet":null,"scanner":null}
	var _cards := {}
	var factory_calls := 0
	var created: Array[Node] = []
	func _name_line(_id: String) -> HBoxContainer:
		factory_calls += 1
		var row := HBoxContainer.new()
		created.append(row)
		return row

class Shop extends Node:
	func display_ids() -> Array: return ["bucket"]
	func live_price(_id: String) -> float: return 25.0

class World extends Node:
	var catalog_panel: Node
	var tech_panel: Node
	var shop: Node

class EmptyHands extends Node:
	var load_amount := 1
	func drop_held() -> void: load_amount = 0
	var pickup_options := []
	func drop_all() -> void: load_amount = 0
	func try_pick(hand_only: bool=false, from_belt: bool=true) -> bool:
		pickup_options = [hand_only,from_belt]
		return true

class LoadedPlayer extends Player:
	var hand := EmptyHands.new()
	var carry := EmptyHands.new()
	var load_amount := 54
	func drop_active_tool() -> void: load_amount = 0
	func _unhandled_input(event: InputEvent) -> void:
		if event is InputEventAction and event.action=="secondary" and event.pressed: load_amount = 0
	func _init() -> void:
		if build.get_parent()==null: add_child(build)
		add_child(hand)
		add_child(carry)

class CompactHotbar extends Player:
	var page_requests := 0
	func select_hotbar_slot(index: int) -> void: current_tool = index
	func select_hotbar_key(index: int) -> void:
		current_tool = [0,1,9][index]
	func page_input(event: InputEvent) -> bool:
		if not event.is_pressed(): return false
		page_requests += 1
		return true

class PagedState extends Node:
	var data := {"hotbar_page":2,"hotbar":PackedStringArray(["arm"]),"hotbar_pages":[["arm"]]}
	func to_dict() -> Dictionary: return data.duplicate(true)
	func from_dict(next: Dictionary) -> void: data = next
	func set_hotbar_page(page: int) -> void:
		data.hotbar_page = page
		data.hotbar = PackedStringArray(["belt"])
		data.hotbar_pages[0][0] = "belt"

class LoadTool extends Node:
	var amount := 54
	func carried_strands() -> int: return amount
	func capacity() -> int: return 162
	func is_full() -> bool: return amount>=162

class LoadPlayer extends Player:
	var shovel := LoadTool.new()
	var pitchfork := LoadTool.new()
	func _init() -> void:
		if build.get_parent()==null: add_child(build)
		add_child(shovel)
		add_child(pitchfork)

class Forcetron extends Node:
	var reach := 0
	var only_kind := ""
	var active := true
	var repaints := 0
	func step_reach() -> void: reach = (reach+1)%3
	func toggle_filter() -> void: only_kind = "paper_roll" if only_kind.is_empty() else ""
	func is_active() -> bool: return active
	func _paint_mode() -> void: repaints += 1
	func _tell_strip(_lit: bool) -> void: pass

class ForcetronPlayer extends Player:
	var forcetron := Forcetron.new()
	func _init() -> void:
		if build.get_parent()==null: add_child(build)
		add_child(forcetron)

class Silo extends Node3D:
	var stored := 30
	var queued := []
	var pending_needles := []

class Workshop extends Node:
	var silos := []

func run(tree: SceneTree) -> Array[String]:
	var adapter: RefCounted = load("res://mods/ftn_coop/game_adapter.gd").new()
	for method in ["local_player_body","select_local_tool","select_local_build","guest_options","set_local_look","shared_summary","pump_local_preview"]:
		if not adapter.has_method(method): return ["Guest controls must use the verified adapter boundary: "+method]
	var errors: Array[String] = []
	if not FileAccess.file_exists("res://mods/ftn_coop/tool_load_state.gd"):
		errors.append("Guests need the host's per-player shovel and pitchfork load, including full and empty transitions.")
	else:
		var loads: RefCounted = load("res://mods/ftn_coop/tool_load_state.gd").new()
		var load_player := LoadPlayer.new()
		var rows: Array = loads.capture({2:load_player})
		if rows!=[{"peer":2,"shovel":{"count":54,"capacity":162,"full":false},"pitchfork":{"count":54,"capacity":162,"full":false}}]:
			errors.append("Tool fill feedback must use the authoritative controller for that peer.")
		load_player.shovel.amount = 162
		loads.accept(loads.capture({2:load_player}))
		if loads.selected(2,1)!={"tool":1,"count":162,"capacity":162,"full":true}:
			errors.append("A full shovel must remain distinguishable from a partly filled pitchfork.")
		load_player.shovel.amount = 0
		loads.accept(loads.capture({2:load_player}))
		if loads.selected(2,1).count!=0 or loads.selected(2,1).full: errors.append("Throwing or emptying must clear the guest's confirmed load indicator.")
		var malformed: Array = loads.current.duplicate(true)
		malformed[0].shovel.count = -1
		if loads.accept(malformed) or loads.selected(2,1).count!=0: errors.append("Invalid tool feedback must leave the previous confirmed load intact.")
		load_player.free()
	var hotbar := CompactHotbar.new()
	adapter.nodes = {"player":hotbar}
	adapter.guest_mode = true
	adapter.select_hotbar_slot(2)
	if hotbar.current_tool!=9: errors.append("The third visible hotbar key must select its displayed building, skipping hidden absolute tool slots.")
	var page := InputEventAction.new()
	page.pressed = true
	if not adapter.handle_hotbar_page_input(page) or hotbar.page_requests!=1: errors.append("Guest hotbar paging must reach the native controller.")
	var state := PagedState.new()
	adapter.nodes.state = state
	adapter._apply_guest_state({"hotbar_page":0,"hotbar":PackedStringArray(["scanner"]),"hotbar_pages":[["scanner"]]})
	var confirmed: Dictionary = adapter._replicated_state()
	if state.data.hotbar_page!=2 or confirmed.hotbar_page!=0 or confirmed.hotbar_pages!=[["scanner"]]:
		errors.append("Host updates must preserve the guest page without changing the replicated host layout.")
	state.free()
	hotbar.free()
	adapter.guest_mode = false
	var player := Player.new()
	var world := World.new()
	var panel := CataloguePanel.new()
	var shop := Shop.new()
	world.catalog_panel = panel
	world.tech_panel = panel
	world.shop = shop
	var title := Label.new()
	title.text = "Schneller scannen"
	panel.add_child(title)
	panel._cards = {"scan_speed":title}
	for id in panel._tiles:
		var tile := Label.new()
		tile.text = "Nadelschrank" if id=="cabinet" else "Scanner"
		panel.add_child(tile)
		panel._tiles[id] = tile
	adapter.nodes = {"world":world,"player":player}
	if adapter.select_local_tool(1).code!="HOST_ONLY": errors.append("Offline selection must remain with the native game.")
	adapter.guest_mode = true
	if not adapter.has_method("apply_local_build_state"):
		errors.append("A guest's native multi-step preview must receive the host-confirmed build anchor.")
	if not adapter.select_local_tool(1).ok or player.current_tool!=1: errors.append("A guest can select an unlocked native tool.")
	if adapter.select_local_tool(2).ok or player.current_tool!=1: errors.append("A guest cannot force a locked native tool.")
	if not adapter.select_local_build("cabinet").ok or adapter.select_local_build("foreign").ok: errors.append("Guest build selection uses only the native catalogue.")
	if adapter.select_local_build("scanner").code!="BUILD_LOCKED": errors.append("A refused native build unlock must be reported.")
	if adapter.has_method("apply_local_build_state"):
		var before_count: int = player.build.placed
		var preview := {"id":"cabinet","state":1,"anchor":Vector3(2,0,3)}
		if not adapter.apply_local_build_state(preview).ok or player.build._state!=1 or player.build._anchor!=Vector3(2,0,3) or player.build.placed!=before_count:
			errors.append("A confirmed anchor must update only the guest preview, without spending or placing locally.")
		preview.anchor = Vector3(INF,0,0)
		if adapter.apply_local_build_state(preview).ok or player.build._anchor!=Vector3(2,0,3): errors.append("Invalid preview updates must leave the previous anchor intact.")
		player.build_id = "other"
		preview.anchor = Vector3.ZERO
		adapter.apply_local_build_state(preview)
		if player.build._anchor!=Vector3(2,0,3): errors.append("A delayed anchor for an old selection must not change a new local selection.")
		player.build_id = "cabinet"
	var remote := Player.new()
	remote.current_tool = 9
	remote.build_id = "underground_belt"
	remote.build._state = 1
	remote.build._anchor = Vector3(3,0,4)
	remote.build._ug_anchor_away = Vector3.LEFT
	adapter.actors[2] = remote
	player.build_id = remote.build_id
	var under: Dictionary = adapter.read_actor_build_state(2)
	if under.get("underground_away")!=Vector3.LEFT or not adapter.apply_local_build_state(under).ok or player.build._ug_anchor_away!=Vector3.LEFT:
		errors.append("The confirmed underground inlet bearing must reach the guest preview.")
	under.underground_away = Vector3.INF
	if adapter.apply_local_build_state(under).ok or player.build._ug_anchor_away!=Vector3.LEFT:
		errors.append("A malformed underground bearing must leave the preview intact.")
	player.build_id = "cabinet"
	adapter.actors.erase(2)
	remote.free()
	var options: Dictionary = adapter.guest_options()
	if options.shop.size()!=1 or not options.shop[0].label.contains("Eimer") or options.buildings.size()!=2 or options.upgrades[0].label!="Schneller scannen": errors.append("Guest choices need readable native titles and bounded catalogue IDs.")
	if panel.factory_calls!=0: errors.append("Reading catalogue titles must not create native menu rows.")
	adapter._perform_action(player,"place",{"id":"cabinet"})
	adapter._perform_action(player,"place",{"id":"cabinet"})
	if player.build.placed!=1: errors.append("Successive placement clicks must preserve the native multi-step build operation.")
	var local_force := ForcetronPlayer.new()
	var remote_force := ForcetronPlayer.new()
	local_force.current_tool = 8
	remote_force.current_tool = 8
	adapter.nodes.player = local_force
	adapter.set_local_peer(2)
	for action in ["forcetron_mode","forcetron_filter"]:
		var registered := InputMap.has_action(action)
		if not registered: InputMap.add_action(action)
		var key := InputEventAction.new()
		key.action = action
		key.pressed = true
		if not adapter.has_method("capture_forcetron_input") or adapter.capture_forcetron_input(key)!=action:
			errors.append("The guest must forward the native Forcetron binding: "+action)
		if not registered: InputMap.erase_action(action)
		adapter.guest_mode = false
		var applied: Dictionary = adapter._perform_action(remote_force,"item_interact",{"operation":action})
		adapter.guest_mode = true
		if not applied.ok:
			errors.append("Forcetron changes must use the host's native tool: "+action)
		else:
			var repaints := local_force.forcetron.repaints
			var event := {"kind":"item_interact","actor":3,"patch":{},"forcetron":applied.value}
			adapter.apply_confirmed_event(event)
			if local_force.forcetron.repaints!=repaints: errors.append("Another guest's settings must remain separate.")
			event.actor = 2
			adapter.apply_confirmed_event(event)
	if remote_force.forcetron.reach!=1 or remote_force.forcetron.only_kind!="paper_roll":
		errors.append("Filter and range must change on the requesting native controller.")
	if local_force.forcetron.reach!=1 or local_force.forcetron.only_kind!="paper_roll":
		errors.append("The guest HUD must reflect the host's confirmed filter and range.")
	remote_force.current_tool = 1
	adapter.guest_mode = false
	if adapter._perform_action(remote_force,"item_interact",{"operation":"forcetron_mode"}).ok:
		errors.append("The Forcetron must be equipped to change its settings.")
	local_force.free()
	remote_force.free()
	adapter.nodes.player = player
	var shop_floor := Workshop.new()
	var silo := Silo.new()
	tree.root.add_child(shop_floor)
	shop_floor.add_child(silo)
	shop_floor.add_child(player)
	shop_floor.silos = [silo]
	adapter.nodes.builds = shop_floor
	player.build.target = silo
	var demolish_count: int = player.build.placed
	var refused: Dictionary = adapter._perform_action(player,"demolish",{})
	if refused.code!="SILO_HOST_ONLY" or player.build.placed!=demolish_count:
		errors.append("A guest tap must preserve a loaded silo and its contents.")
	silo.stored = 0
	if not adapter._perform_action(player,"demolish",{}).ok or player.build.placed!=demolish_count+1:
		errors.append("A guest must still be able to remove an empty silo.")
	shop_floor.remove_child(player)
	shop_floor.free()
	adapter.nodes.erase("builds")
	var loaded := LoadedPlayer.new()
	loaded.current_tool = 1
	var pick: Dictionary = adapter._perform_action(loaded,"item_interact",{"operation":"pick"})
	if not pick.ok or loaded.carry.pickup_options!=[false,false]:
		errors.append("The V19.6 use binding must pick up loose props without taking cargo off a conveyor.")
	var secondary: Dictionary = adapter._perform_action(loaded,"item_interact",{"operation":"secondary"})
	if not secondary.ok or loaded.load_amount!=0 or loaded.current_tool!=1:
		errors.append("A guest secondary action must use native emptying behavior while keeping the equipped tool.")
	loaded.load_amount = 54
	adapter._perform_action(loaded,"item_interact",{"operation":"drop"})
	if loaded.load_amount!=0: errors.append("Drop must use the native active-tool route, including a loaded shovel.")
	if loaded.hand.load_amount!=0 or loaded.carry.load_amount!=0: errors.append("Dropping the active tool must also release independent hand and carried objects.")
	loaded.free()
	for row in panel.created: row.free()
	player.free()
	world.free()
	panel.free()
	shop.free()
	return errors
