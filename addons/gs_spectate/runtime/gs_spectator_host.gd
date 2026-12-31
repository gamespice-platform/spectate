class_name GSSpectatorHost
extends GSSimSpectatorHost

## The wrapper every game wrote around [GSSpectatorManager]: build it, bind the game questions, forward the viewer calls.
## Subclass and override [code]_participants[/code], [code]_team_of[/code], [code]_is_alive[/code], [code]_pose_of[/code] (see [method eye_pose]) and [code]_current_tick[/code]; add_child, [code]setup()[/code], then [code]advance_live()[/code] once a tick.
## Keys are [String] like the manager's; a game keyed by [int] or [StringName] converts in its subclass, and one that needs more overrides the method and calls [code]super[/code].

## A viewer's view changed, by a call here, a retarget or a timer.
signal view_changed(key: String)

## Seconds the death cam holds. Converted with [member tick_rate].
@export var death_cam_seconds: float = 1.0
## Seconds the freeze cam holds on the killer. 0 skips it.
@export var freeze_cam_seconds: float = 1.5
@export var chase_distance: float = 3.5
@export var chase_height: float = 0.9
## How long the history ring is. Raise it with [code]rules.delay_ticks[/code].
@export var history_seconds: float = 4.0
## Ticks per second of the game's simulation.
@export var tick_rate: int = 64
## Metres from a body's origin to its eyes, for [method eye_pose].
@export var eye_height: float = 1.6
## Whether a client runs the chain itself. A mirror is told by the server instead.
@export var authoritative: bool = true
## An automatic choice of target goes to a team-mate when there is one.
@export var prefer_own_side: bool = false
## Roaming is asked of the authority and only by somebody who is out: a mirror and a playing viewer get CODE_STATE, and [method can_roam] is false for a player.
@export var guard_roam: bool = false
## Key name shown in [method line_for]; the game binds the key.
@export var roam_key: String = "G"
## The local viewer. Non-empty: a left click or a screen tap that nothing else handled steps to the next target. Empty: the game binds input itself.
@export var tap_key: String = ""
## The game's own rules object, so cvars it bound are the rules in use. Null: a new one.
@export var rules: GSSpectatorRules = null

## [code](key: String) -> String[/code]: a name for the HUD line. Default: the key.
var name_fn: Callable = Callable()
## [code](key: String) -> int[/code]: which fixed camera a viewer in FIXED mode gets.
var fixed_index_fn: Callable = Callable()

var manager: GSSpectatorManager = null
var _result_script: Script = GSResult

var _stepping: bool = false
var _preferring: bool = false
var _seen_dead: Dictionary[String, bool] = {}


## Builds the manager. Call once, after the game's roster exists.
func setup() -> GSResult:
	manager = GSSpectatorManager.new()
	manager.name = "SpectatorManager"
	manager.authoritative = authoritative
	manager.rules = tune_rules(rules if rules != null else GSSpectatorRules.new())
	manager.participants_fn = _participants
	manager.team_fn = _team_of
	manager.alive_fn = _is_alive
	manager.pose_fn = _pose_of
	manager.body_fn = _body_of
	add_child(manager)

	var res := manager.setup()
	if not res.ok:
		manager.queue_free()
		manager = null
		return res.wrap("spectator host")

	manager.view_changed.connect(_on_view_changed)
	manager.retargeted.connect(_on_retargeted)
	GSLog.debug(_channel(), "spectating is set up", {
		"authoritative": authoritative,
		"force_camera": manager.rules.force_camera,
		"roaming": manager.rules.roaming_permitted(),
	})
	return GSResult.success(null)


## Everybody who could be watched.
func _participants() -> PackedStringArray:
	return PackedStringArray()


## Zero is no team.
func _team_of(_key: String) -> int:
	return 0


func _is_alive(_key: String) -> bool:
	return true


## Where somebody's eyes are, from where this process draws them. See [method eye_pose].
func _pose_of(_key: String) -> Transform3D:
	return Transform3D.IDENTITY


## Where a dead player's body is now, or Vector3.INF for none. See [member GSSpectatorRules.death_cam_on_body].
func _body_of(_key: String) -> Vector3:
	return Vector3.INF


## The simulation's tick, for [method advance_live] and [method death].
func _current_tick() -> int:
	return 0


## The game's rule defaults beyond the exports, on [param r] (which is returned). The
## operator's [code]force_camera[/code] and [code]allow_roaming[/code] are not set here.
func _tune_rules(r: GSSpectatorRules) -> GSSpectatorRules:
	return r


## The GSLog channel. Override to log under the game's own.
func _channel() -> String:
	return "spectate.host"


## Applies the exports and then the game's hook to [param r].
func tune_rules(r: GSSpectatorRules) -> GSSpectatorRules:
	var rate := float(maxi(tick_rate, 1))
	r.death_cam_ticks = int(death_cam_seconds * rate)
	r.freeze_cam_ticks = int(freeze_cam_seconds * rate)
	r.chase_distance = chase_distance
	r.chase_height = chase_height
	r.history_ticks = maxi(int(history_seconds * rate), 2)
	return _tune_rules(r)


## A transform from a body's position and its pitch and yaw in degrees, eyes above it.
func eye_pose(position: Vector3, pitch_deg: float, yaw_deg: float) -> Transform3D:
	var basis := Basis.from_euler(Vector3(deg_to_rad(pitch_deg), deg_to_rad(yaw_deg), 0.0))
	return Transform3D(basis, position + Vector3(0.0, eye_height, 0.0))


func _unset() -> GSResult:
	return GSResult.fail(GSError.CODE_STATE, "Spectating is not set up.")


## The free-roam key. Refused with a line to show when roaming is off.
func toggle_roam(key: String) -> GSResult:
	if manager == null:
		return _unset()
	if guard_roam:
		if not authoritative:
			return GSResult.fail(GSError.CODE_STATE, "A mirror is told, not asked.")
		if not manager.is_spectating(key):
			return GSResult.fail(GSError.CODE_STATE, "You are playing, not watching.")
	if not manager.can_roam(key):
		return GSResult.fail(GSError.CODE_FORBIDDEN, "Free roam is off on this server.")
	return manager.toggle_roam(key)


## Operator change of [code]force_camera[/code] (0 to 2), from the next decision on.
func set_force_camera(force_camera: int) -> void:
	if manager == null or manager.rules == null:
		return
	manager.rules.force_camera = clampi(force_camera, 0, 2)
	GSLog.info(_channel(), "the spectator policy changed", {
		"force_camera": manager.rules.force_camera,
	})


## The map's fixed cameras, for FIXED mode and the nobody-left-to-watch fallback.
func set_overviews(cameras: Array[Transform3D]) -> void:
	if manager != null:
		manager.fixed_cameras = cameras


) -> void:
	if manager == null:
		return
	var view := manager.view(key)
	view.mode = clampi(mode, 0, GSSpectatorView.Mode.size() - 1) as GSSpectatorView.Mode
	view.target = target
	view.killer = killer
	view.death_position = death_at
	view.until_tick = -1
	view_changed.emit(key)


## One HUD line, or "" while playing; on a touch screen it says "tap" and names no keys. Override for a game's own wording.
func _name_of(key: String) -> String:
	if name_fn.is_valid():
		return String(name_fn.call(key))
	return key


func describe() -> Dictionary:
	return manager.describe() if manager != null else {}


func describe_lines() -> PackedStringArray:
	if manager == null:
		return PackedStringArray(["spectate: not set up"])
	return manager.describe_lines()
