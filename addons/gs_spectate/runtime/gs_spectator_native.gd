class_name GSSpectatorNative
extends RefCounted

## The tick over the spectators is gs-sim's ([code]GSSimSpectate[/code]), whole: it finds the viewers something happened to and
## calls [GSSpectatorManager] for those. There is no script walk; without gs-sim one error says so and no view moves by itself.

## [code]() -> Variant[/code]: the game's players, int id to an object whose [code]health.alive[/code] is what
## [code]alive_fn[/code] answers. gs-sim then reads them without a call a player. Unset, or null: it asks
## [code]alive_fn[/code]. Asked once a walk.
var players_fn: Callable = Callable()

## [code](player: Object) -> bool[/code]: whether a player of [member players_fn] may be read so; [code]alive_fn[/code] is
## asked for any other. Asked once a script. Unset, all may.
var plain_fn: Callable = Callable()

## gs-sim's walk; it makes and keeps it here itself.
var _walk: Object = null
