-- Level of detail for every evil mod, judged in pixels on screen, so zooming in brings detail back with it.
-- One view, one cost readout and one quality are shared, so a slow frame doesn't make each mod panic on its own.
--
--   local BANDS = { { px = 40, sides = 6 }, { px = 0, sides = 3 } }
--   local band = Evil.Band(self, Evil.Pixels(self:GetPos(), height), BANDS)
--   Evil.Cost("crawler", SysTime() - start)
--
-- Start with Evil.Pixels and Evil.Band, the quality controller at the bottom ties it together.

local QUALITY_FPS = { 30, 40 } -- below the first quality eases down, if the evil mods are a real share of the frame. Above the second it eases back
local QUALITY_SHARE = 0.15 -- share of the frame the evil mods have to be taking before cutting them is worth it
local QUALITY_FLOOR = 0.3
local QUALITY_DROP, QUALITY_RISE = 0.4, 0.15 -- per second, slow so nothing pops
local SMOOTH = 0.05
local BAND_SLACK = 0.12 -- a band has to be cleared by this much to switch, so a slow zoom doesn't flicker
local VIEW_SLACK = 16
local STALE_FRAMES = 2

local cv_cost = CreateClientConVar("evil_cost", "0", false, false, "Show how many milliseconds a frame each evil mod takes to draw, and the quality they're drawing at")
local cv_check = CreateClientConVar("evil_view_check", "0", false, false, "Debug: shows where a test point should land on screen next to where it does, to check the zoom maths")


--[[ The player's own view ]]

-- Kept as numbers, so per-thing culling stays plain arithmetic.
-- f, r and u are the view's forward, right and up. tan and sec are of the half-angles, for frustum tests.
-- pxPerUnit is how many pixels one unit is across at a depth of one unit
local screen = {
	frame = -1, origin = Vector(0, 0, 0), x = 0, y = 0, z = 0,
	fx = 1, fy = 0, fz = 0, rx = 0, ry = 1, rz = 0, ux = 0, uy = 0, uz = 1,
	tanH = 1, tanV = 0.75, secH = 1.414, secV = 1.25, pxPerUnit = 720,
}
-- Last frame's view, for Think and the like. Draws use Evil.GetScreen
Evil.Screen = screen

-- The engine's fov is across a 4:3 screen, so the vertical half-angle comes from that and the real aspect widens it
local function Aim(origin, angles, fov)
	local s = screen
	s.x, s.y, s.z = origin:Unpack()
	s.origin:SetUnpacked(s.x, s.y, s.z)
	s.fx, s.fy, s.fz = angles:Forward():Unpack()
	s.rx, s.ry, s.rz = angles:Right():Unpack()
	s.ux, s.uy, s.uz = angles:Up():Unpack()
	local tv = math.tan(math.rad(fov) * 0.5) * 0.75
	s.tanV, s.tanH = tv, tv * ScrW() / ScrH()
	s.secV, s.secH = math.sqrt(1 + tv * tv), math.sqrt(1 + s.tanH * s.tanH)
	s.pxPerUnit = ScrH() * 0.5 / tv
	s.frame = FrameNumber()
end

hook.Add("RenderScene", "EvilScreen", function(origin, angles, fov)
	Aim(origin, angles, fov)
end)

-- Another addon's RenderScene can return early and skip ours, then the view setup stands in.
-- Mirrors and cameras render into a target, and keep last frame's view instead of theirs, until it goes stale
local function Refresh()
	local frame = FrameNumber()
	if screen.frame == frame then return end
	if render.GetRenderTarget() and frame - screen.frame <= STALE_FRAMES then return end
	local setup = render.GetViewSetup()
	Aim(setup.origin, setup.angles, setup.fov_unscaled or setup.fov)
end

--[[---------------------------------------------------------
	Evil.GetScreen
	The player's view this frame, for culling and sizing by hand. Call it while drawing.
	@return The Evil.Screen table, read it, don't write it.
--]]---------------------------------------------------------
function Evil.GetScreen()
	Refresh()
	return screen
end

--[[---------------------------------------------------------
	Evil.MainView
	Whether this is the player's own view, not a mirror's or a camera's. They don't share the
	player's zoom, so draw them at full detail and don't let them move anything along.
	@param depth, sky, sky3d: A render hook's arguments, if there are any.
	@return boolean
--]]---------------------------------------------------------
function Evil.MainView(depth, _, sky3d)
	if depth or sky3d then return false end
	if screen.frame ~= FrameNumber() then return true end
	if not render.GetRenderTarget() then return true end
	local ex, ey, ez = EyePos():Unpack()
	local dx, dy, dz = ex - screen.x, ey - screen.y, ez - screen.z
	return dx * dx + dy * dy + dz * dz < VIEW_SLACK * VIEW_SLACK
end


--[[ Cost and quality ]]

local quality = 1
local pending, cost = {}, {}
local frameMs, evilMs = 16, 0

--[[---------------------------------------------------------
	Evil.Cost
	Reports time a mod spent drawing this frame. Call it as often as you like, it adds up.
	What it adds up to decides when quality drops.
	@param name: The mod's part, for the evil_cost readout.
	@param seconds: SysTime() taken.
--]]---------------------------------------------------------
function Evil.Cost(name, seconds)
	pending[name] = (pending[name] or 0) + seconds
end

-- 1 when there's time to spare, down to QUALITY_FLOOR while the evil mods drag a slow frame
function Evil.Quality()
	return quality
end

--[[---------------------------------------------------------
	Evil.Pixels
	How many pixels across something width units wide at pos looks, shrunk by the quality.
	Evil.PixelsAt(x, y, z, width) is the same, for things kept as numbers.
	@param pos: Vector.
	@param width: Units.
	@return number
--]]---------------------------------------------------------
function Evil.PixelsAt(x, y, z, width)
	Refresh()
	local dx, dy, dz = x - screen.x, y - screen.y, z - screen.z
	return width * screen.pxPerUnit * quality / math.max(1, math.sqrt(dx * dx + dy * dy + dz * dz))
end

function Evil.Pixels(pos, width)
	local x, y, z = pos:Unpack()
	return Evil.PixelsAt(x, y, z, width)
end

--[[---------------------------------------------------------
	Evil.OnScreen
	Whether any of a sphere is inside the player's view. For mirrors and cameras, which see
	somewhere else, don't cull with it, see Evil.MainView.
	@param x, y, z: The sphere's middle.
	@param radius: Units.
	@return boolean
--]]---------------------------------------------------------
function Evil.OnScreen(x, y, z, radius)
	Refresh()
	local s = screen
	local dx, dy, dz = x - s.x, y - s.y, z - s.z
	local depth = s.fx * dx + s.fy * dy + s.fz * dz
	if depth < -radius then return false end
	if math.abs(s.rx * dx + s.ry * dy + s.rz * dz) - depth * s.tanH > radius * s.secH then return false end
	return math.abs(s.ux * dx + s.uy * dy + s.uz * dz) - depth * s.tanV <= radius * s.secV
end

local chosen = setmetatable({}, { __mode = "k" }) -- band table to { thing = row index }

--[[---------------------------------------------------------
	Evil.Band
	Picks the first row of a band table whose px the size fits.
	Switching needs a little past the line, remembered per thing, so it doesn't flicker.
	@param thing: What's being drawn, anything that can be a table key. Its pick is kept per band table.
	@param px: Its size on screen, from Evil.Pixels.
	@param bands: Rows in order of falling px, the last at 0.
	@return The row.
--]]---------------------------------------------------------
function Evil.Band(thing, px, bands)
	local byThing = chosen[bands]
	if not byThing then
		byThing = setmetatable({}, { __mode = "k" })
		chosen[bands] = byThing
	end

	local want = #bands
	for i, row in ipairs(bands) do
		if px >= row.px then
			want = i
			break
		end
	end

	local was = byThing[thing]
	if was and want < was then
		local up = was
		for i = was - 1, want, -1 do
			if px < bands[i].px * (1 + BAND_SLACK) then break end
			up = i
		end
		want = up
	elseif was and want > was then
		local down = was
		for i = was, want - 1 do
			if px >= bands[i].px / (1 + BAND_SLACK) then break end
			down = i + 1
		end
		want = down
	end

	byThing[thing] = want
	return bands[want]
end

-- Think runs before the frame draws, so pending holds last frame's costs.
-- Quality only drops when the evil mods are part of the problem, lag from elsewhere leaves it alone.
-- Once it's down it holds until the frame rate recovers, so it can't chase its own savings back up
hook.Add("Think", "EvilQuality", function()
	local dt = math.min(RealFrameTime(), 0.1)
	frameMs = Lerp(SMOOTH, frameMs, RealFrameTime() * 1000)

	local total = 0
	for name, seconds in pairs(pending) do
		cost[name] = Lerp(SMOOTH, cost[name] or 0, seconds * 1000)
		total = total + seconds
		pending[name] = 0
	end
	evilMs = Lerp(SMOOTH, evilMs, total * 1000)

	local fps = 1000 / math.max(frameMs, 1)
	if fps < QUALITY_FPS[1] and evilMs > frameMs * QUALITY_SHARE then
		quality = math.max(QUALITY_FLOOR, quality - QUALITY_DROP * dt)
	elseif fps > QUALITY_FPS[2] then
		quality = math.min(1, quality + QUALITY_RISE * dt)
	end
end)

hook.Add("HUDPaint", "EvilCost", function()
	if not cv_cost:GetBool() then return end
	local y = 120
	draw.SimpleText(("evil mods       %.2f ms of a %.1f ms frame, quality %.2f"):format(evilMs, frameMs, quality), "BudgetLabel", 24, y, color_white)
	for name, ms in SortedPairs(cost) do
		y = y + 14
		draw.SimpleText(("  %-16s%.2f ms"):format(name, ms), "BudgetLabel", 24, y, color_white)
	end
end)

-- A point ahead, to the side and up, should land on the green square. If the red one is somewhere else the zoom maths is off
hook.Add("HUDPaint", "EvilViewCheck", function()
	if not cv_check:GetBool() or screen.frame < 0 then return end
	local s = screen
	local ahead, side, rise = 1000, 400, 250
	local p = Vector(
		s.x + s.fx * ahead + s.rx * side + s.ux * rise,
		s.y + s.fy * ahead + s.ry * side + s.uy * rise,
		s.z + s.fz * ahead + s.rz * side + s.uz * rise)
	local actual = p:ToScreen()
	local sx = ScrW() * 0.5 * (1 + side / ahead / s.tanH)
	local sy = ScrH() * 0.5 * (1 - rise / ahead / s.tanV)
	surface.SetDrawColor(0, 255, 0)
	surface.DrawRect(sx - 4, sy - 4, 8, 8)
	surface.SetDrawColor(255, 0, 0)
	surface.DrawRect(actual.x - 2, actual.y - 2, 4, 4)
	draw.SimpleText(("expected %.0f, %.0f   actual %.0f, %.0f"):format(sx, sy, actual.x, actual.y), "BudgetLabel", 24, 100, color_white)
end)
