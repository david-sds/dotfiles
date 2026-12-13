G = require("core.globals")
U = require("core.utils")

hl.bind("CTRL + ALT + L", hl.dsp.exec_cmd("~/.local/share/quickshell-lockscreen/lock.sh"))

hl.bind("SUPER + mouse_up", U.change_zoom(-0.5))
U.multibind({
	"SUPER + minus",
	"SUPER + KP_Subtract",
}, U.change_zoom(-0.5), { repeating = true })

hl.bind("SUPER + mouse_down", U.change_zoom(0.5))
U.multibind({
	"SUPER + equal",
	"SUPER + KP_Add",
}, U.change_zoom(0.5), { repeating = true })

hl.bind("SUPER + SHIFT + equal", U.reset_zoom())

hl.bind("SUPER + CTRL + L", U.toggle_layout)

hl.bind("SUPER + SPACE", hl.dsp.exec_cmd("walker"))
hl.bind("SUPER + Q", hl.dsp.window.close())
hl.bind("SUPER + F", hl.dsp.window.fullscreen())
hl.bind("SUPER + T", hl.dsp.window.float())
hl.bind("SUPER + Y", hl.dsp.window.pseudo())
hl.bind("SUPER + R", hl.dsp.layout("togglesplit"))

hl.bind("SUPER + apostrophe", hl.dsp.workspace.toggle_special())
hl.bind("SUPER + grave", hl.dsp.workspace.toggle_special())

hl.bind("SUPER + CTRL + J", hl.dsp.layout("splitratio +0.1"))
hl.bind("SUPER + CTRL + K", hl.dsp.layout("splitratio -0.1"))

hl.bind("SUPER + G", U.toggle_gaps)
hl.bind("SUPER + O", U.toggle_opacity)
hl.bind("SUPER + RETURN", hl.dsp.exec_cmd(G.terminal))
hl.bind("SUPER + E", hl.dsp.exec_cmd(G.fileManager))
hl.bind("SUPER + B", hl.dsp.exec_cmd(G.browser))
hl.bind("SUPER + C", hl.dsp.exec_cmd("pkill hyprpicker || hyprpicker -a"))
hl.bind("SUPER + SHIFT + B", hl.dsp.exec_cmd("open-floating-tui " .. G.bluetooth)) -- bluetui
hl.bind("SUPER + SHIFT + W", hl.dsp.exec_cmd("open-floating-tui " .. G.wifi)) -- impala
hl.bind("SUPER + SHIFT + A", hl.dsp.exec_cmd("open-floating-tui " .. G.audio)) -- wiremix
hl.bind("SUPER + SHIFT + S", hl.dsp.exec_cmd("open-floating-tui " .. G.system)) -- btop

hl.bind("SUPER + ESCAPE", hl.dsp.exec_cmd("walker-powermenu"))

hl.bind("PRINT", hl.dsp.exec_cmd("hyprshot -m region -z"))
hl.bind(
	"SHIFT + PRINT",
	hl.dsp.exec_cmd("hyprshot -m region -z --raw | satty --filename - --floating-hack")
)
hl.bind("SUPER + PRINT", hl.dsp.exec_cmd("hyprshot -m window"))
hl.bind(
	"SUPER + SHIFT + PRINT",
	hl.dsp.exec_cmd("hyprshot -m window --raw | satty --filename - --floating-hack")
)

hl.bind("SUPER + H", hl.dsp.focus({ direction = "left" }))
hl.bind("SUPER + L", hl.dsp.focus({ direction = "right" }))
hl.bind("SUPER + K", hl.dsp.focus({ direction = "up" }))
hl.bind("SUPER + J", hl.dsp.focus({ direction = "down" }))

hl.bind("SUPER + SHIFT + H", hl.dsp.window.move({ direction = "left" }))
hl.bind("SUPER + SHIFT + L", hl.dsp.window.move({ direction = "right" }))
hl.bind("SUPER + SHIFT + K", hl.dsp.window.move({ direction = "up" }))
hl.bind("SUPER + SHIFT + J", hl.dsp.window.move({ direction = "down" }))

for i = 1, 10 do
	local key = i % 10
	hl.bind("SUPER + " .. key, hl.dsp.focus({ workspace = i }))
	hl.bind("SUPER + SHIFT + " .. key, hl.dsp.window.move({ workspace = i, follow = true }))
end

local function get_relative_workspace_id(diff)
	local wid = hl.get_active_workspace().id
	return ((wid + diff - 1) % 10) + 1
end

hl.bind("SUPER + N", function()
	hl.dispatch(hl.dsp.focus({
		workspace = get_relative_workspace_id(1),
	}))
end)
hl.bind("SUPER + P", function()
	hl.dispatch(hl.dsp.focus({
		workspace = get_relative_workspace_id(-1),
	}))
end)
hl.bind("SUPER + SHIFT + N", function()
	hl.dispatch(hl.dsp.window.move({
		workspace = get_relative_workspace_id(1),
		follow = true,
	}))
end)
hl.bind("SUPER + SHIFT + P", function()
	hl.dispatch(hl.dsp.window.move({
		workspace = get_relative_workspace_id(-1),
		follow = true,
	}))
end)

hl.bind("SUPER + mouse:272", hl.dsp.window.drag(), { mouse = true })
hl.bind("SUPER + mouse:273", hl.dsp.window.resize(), { mouse = true })

hl.bind(
	"SUPER + LEFT",
	hl.dsp.window.resize({ x = -50, y = 0, relative = true }),
	{ repeating = true }
)
hl.bind(
	"SUPER + RIGHT",
	hl.dsp.window.resize({ x = 50, y = 0, relative = true }),
	{ repeating = true }
)
hl.bind(
	"SUPER + UP",
	hl.dsp.window.resize({ x = 0, y = -50, relative = true }),
	{ repeating = true }
)
hl.bind(
	"SUPER + DOWN",
	hl.dsp.window.resize({ x = 0, y = 50, relative = true }),
	{ repeating = true }
)

hl.bind(
	"XF86AudioRaiseVolume",
	hl.dsp.exec_cmd("wpctl set-volume -l 1 @DEFAULT_AUDIO_SINK@ 5%+"),
	{ repeating = true, locked = true }
)
hl.bind(
	"XF86AudioLowerVolume",
	hl.dsp.exec_cmd("wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-"),
	{ repeating = true, locked = true }
)
hl.bind(
	"XF86AudioMute",
	hl.dsp.exec_cmd("wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"),
	{ repeating = true, locked = true }
)
hl.bind(
	"XF86AudioMicMute",
	hl.dsp.exec_cmd("wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle"),
	{ repeating = true, locked = true }
)
hl.bind(
	"XF86MonBrightnessUp",
	hl.dsp.exec_cmd("brightnessctl -e4 -n2 set 5%+"),
	{ repeating = true, locked = true }
)
hl.bind(
	"XF86MonBrightnessDown",
	hl.dsp.exec_cmd("brightnessctl -e4 -n2 set 5%-"),
	{ repeating = true, locked = true }
)

hl.bind("XF86AudioNext", hl.dsp.exec_cmd("playerctl next"), { locked = true })
hl.bind("XF86AudioPause", hl.dsp.exec_cmd("playerctl play-pause"), { locked = true })
hl.bind("XF86AudioPlay", hl.dsp.exec_cmd("playerctl play-pause"), { locked = true })
hl.bind("XF86AudioPrev", hl.dsp.exec_cmd("playerctl previous"), { locked = true })

hl.bind("ALT + TAB", hl.dsp.window.cycle_next({ next = true }))
hl.bind("ALT + SHIFT + TAB", hl.dsp.window.cycle_next({ next = false }))
