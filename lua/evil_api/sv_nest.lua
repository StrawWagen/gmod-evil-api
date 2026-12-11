-- Nests: where a creature lays its egg, and the lineage that brings its young back to lay there too.
--
--   Evil.Nest.Install(ENT, {
--   	radius = 18,                    -- the egg's radius
--   	egg = "evil_crawler_egg",       -- the class it lays
--   	debug = "evil_crawler_debug_eggs",
--   	Enabled = function() return EvilCrawler.Setting("eggs") > 0 end,
--   	Pose = function(ent) return ent:GetPos(), ent.BodyUp, ent.BodyHeight end,
--   	Busy = function(ent) end,      -- why it can't go laying right now, nil when it can
--   	Walk = function(ent, pos, ...) ent.Goal = pos end, -- ... is what EggSeek got after now
--   	Laid = function(ent, egg) end, -- optional, once an egg is planted
--   })
--
-- Then call ENT:EggCheck(now) as it walks about, and ENT:EggSeek(now, ...) when it has nothing better
-- to do. Both need self.EggReady set, which the creature does when it has eaten.
--
-- Nests have a lineage. A creature hatched from an egg remembers the nest it came from, its Home, and
-- goes back there to lay. A nest whose young live long enough to eat keeps growing, one whose young
-- don't dies out, so the nests that work are the ones that last, with nothing scoring them.
-- A creature with no home founds a nest somewhere secluded: a spot nobody is looking at, closed in
-- around it, ideally a corner under a roof, and hidden from the open map and the walkways near it.
-- That nest becomes its home. A home that is being watched and has no eggs left has been found and
-- destroyed, and its creature founds a new one.
--
-- Start at the bottom: Install puts it all on the creature. Everything judges a spot with Measure.

Evil.Nest = Evil.Nest or {}
local Nest = Evil.Nest

-- How far the bottom of the egg sits off the face it rests on, so it stands on the surface instead of
-- sinking into it. Walls and ceilings sink it in a little instead, so a glued egg looks stuck on
-- rather than hovering next to the surface.
local EGG_REST = 0.6
local EGG_SINK = 1.5
local WALL_GAP = 0.5     -- how close it snugs up to a neighbouring wall
local SUPPORT_REACH = 10 -- how far under its rim the surface may drop away before it counts as overhanging
local FIT_DIRS = 8       -- directions along the face checked for a wall inside the ball
local EGG_REACH = 56     -- how far past its own height it looks for a surface
local EGG_SCAN = 1.5     -- seconds between checks while it walks
local EGG_LAY_RANGE = 80 -- how close it has to get to the chosen nest to plant, on top of its own height

local NEST_MIN = 160     -- closest nest it looks for
local NEST_RANGE = 1600  -- furthest nest it looks for
local NEST_TRIES = 16    -- surfaces tried per search
local NEST_GAP = 1.5     -- seconds between searches
local NEST_HOLD = 25     -- seconds it walks at one nest before giving up on it
local NEST_SPREAD = 400  -- eggs this close to a home count as that nest's
local HOME_HOLD = 90     -- seconds a trip home can take before it counts as a miss
local HOME_MISSES = 3    -- trips that don't get home, or lays that find no room there, before it gives up on it

-- What the verdict is measured against. Printed by the debug overlay so the numbers mean something.
-- Hard requirements: room for the egg in front of the face, at least one wall meeting the face (an
-- edge between two planes; a full corner is better but not needed), room for the ball on solid
-- surface without poking into a wall, and nobody looking at the spot right now. Past those
-- it has to be secluded enough: tucked in, roofed over, and out of sight of the open map.
local EGG_ROOF = 160       -- a roof this close counts as cover
local ROOF_REACH = EGG_ROOF + 40

local SHELL_RAYS = 20      -- rays fanned over the half-sphere in front of the face
local SHELL_NEAR = 192     -- a ray that hits within this counts as shelter
local SHELL_FAR = 1024     -- a ray that runs this far without hitting is a view out into the open
local CORNER_REACH = 112   -- side walls this close count toward a corner
local WATCH_RANGE = 4000   -- players further than this are not watching
local VIEW_RANGE = 1200    -- walkways further than this do not count
local VIEW_SAMPLES = 16    -- nav areas tested for a line of sight to the spot
local SECLUDED = 0.25      -- seclusion it needs, 0 (open floor) to 1 (sealed pocket)
local EDGE_SCORE = 0.8     -- what one wall (an edge) is worth against a full two-wall corner

-- How the shelter score is put together; they add up to 1.
local W_SHELL, W_CLOSE, W_CORNER, W_ROOF = 0.35, 0.15, 0.3, 0.2
local EXPOSED = 0.3        -- how much a fully exposed spot loses off its shelter score

local function Brush(from, to)
	return util.TraceLine({ start = from, endpos = to, mask = MASK_SOLID_BRUSHONLY })
end

-- Two directions lying in the face, square to each other and to the normal.
local function Frame(normal)
	local side = normal:Cross(Vector(0, 0, 1))
	if side:LengthSqr() < 1e-4 then side = normal:Cross(Vector(1, 0, 0)) end
	side:Normalize()
	return side, normal:Cross(side)
end

----------------------------------------------------------------------------------------------------
-- Judging a spot
-- Measure takes a point on a face and works out whether an egg can go there, and how hidden it is.
-- spec is what Install was given, with the sizes worked out from its radius.

-- The fan of shell rays in the face's own frame (z out of the face), spread evenly with a
-- golden-angle spiral and kept off the grazing edge where they would just skim the surface.
local SHELL = {}
do
	local golden = math.pi * (3 - math.sqrt(5))
	for i = 0, SHELL_RAYS - 1 do
		local z = 0.08 + 0.92 * (i + 0.5) / SHELL_RAYS
		local r = math.sqrt(1 - z * z)
		local a = golden * i
		SHELL[#SHELL + 1] = { math.cos(a) * r, math.sin(a) * r, z }
	end
end

-- Whether the ball fits on the face: no wall inside it along the face, and solid surface under its rim
-- all round, so it is not hanging half off a ledge. Returns the angle it is planted at, standing on the
-- face at a random turn, or nil when it does not fit.
local function FitAngle(spec, at, normal)
	local side, other = Frame(normal)
	for i = 0, FIT_DIRS - 1 do
		local a = i / FIT_DIRS * math.pi * 2
		local d = (side * math.cos(a) + other * math.sin(a)) * spec.room
		local tr = Brush(at, at + d)
		if tr.Hit or tr.StartSolid then return nil end
		local rim = at + d * 0.6
		local under = Brush(rim, rim - normal * (EGG_REST + SUPPORT_REACH))
		if not under.Hit or under.StartSolid then return nil end
	end
	local ang = side:AngleEx(normal)
	ang:RotateAroundAxis(normal, math.Rand(0, 360))
	return ang
end

-- Whether any living player has a clear line to the spot from close enough to notice it.
local function Watched(spot)
	for _, ply in ipairs(player.GetAll()) do
		if ply:Alive() then
			local eye = ply:EyePos()
			if eye:DistToSqr(spot) < WATCH_RANGE * WATCH_RANGE and not Brush(eye, spot).Hit then return true end
		end
	end
	return false
end

-- The share of the walkable places around the spot that can see it, from standing eye height.
-- Nil when the map has no navmesh; the open view out of the shell stands in for it then.
local function Walkways(spot)
	if not navmesh.IsLoaded() then return nil end
	local areas = navmesh.Find(spot, VIEW_RANGE, VIEW_RANGE, VIEW_RANGE)
	if #areas == 0 then return nil end
	local seen, tried = 0, math.min(VIEW_SAMPLES, #areas)
	for _ = 1, tried do
		local area = table.remove(areas, math.random(#areas))
		if not Brush(area:GetCenter() + Vector(0, 0, 56), spot).Hit then seen = seen + 1 end
	end
	return seen / tried
end

-- Whether a live egg lies within radius of pos. Any creature's egg: a nest is no place for two kinds.
local function EggsNear(pos, radius)
	for _, ent in ipairs(ents.FindInSphere(pos, radius)) do
		if ent.IsEvilEgg and not ent.Broken and not ent.Hatched then return true end
	end
	return false
end

-- Every number a verdict is made of, cheapest first. Once a hard requirement fails the rest is left
-- unmeasured (nil), so a long search does not pay for spots that could never pass. All the probes
-- are brush-only: props, npcs and players standing about neither block a spot nor count as cover.
-- Laying at home only needs room for the egg: the nest already proved itself by raising this creature.
-- r.at is always a point on the face. The egg's centre goes a radius out from it.
local function Measure(spec, at, normal, home)
	local r = { normal = normal, rays = {}, home = home }
	local from = at + normal * 2

	local front = Brush(from, from + normal * spec.openReach)
	r.open = front.StartSolid and 0 or front.Fraction * spec.openReach
	r.clear = r.open >= spec.open
	r.at = at
	if not r.clear then return r end

	-- Walls round the face. Slide the egg along the face until it sits snug against the nearest wall on
	-- each axis, so it nestles into the edge (or corner) instead of sitting wherever the probe landed.
	local side, other = Frame(normal)
	local dirs = { side, other, -side, -other }
	local dist = {}
	for i, dir in ipairs(dirs) do
		local tr = Brush(from, from + dir * CORNER_REACH)
		dist[i] = (tr.Hit and not tr.HitSky and not tr.StartSolid) and tr.Fraction * CORNER_REACH or nil
	end
	local snug = at
	for axis = 1, 2 do
		local a, b = dist[axis], dist[axis + 2]
		local i = (a and (not b or a <= b)) and axis or (b and axis + 2) or nil
		if i then
			local shift = dist[i] - spec.room - WALL_GAP
			if shift > 0 then snug = snug + dirs[i] * shift end
		end
	end
	-- Walls and ceilings: sink it in a little so it reads as stuck on.
	if normal.z < 0.7 then snug = snug - normal * EGG_SINK end
	r.at = snug
	from = snug + normal * 2

	local walls = (dist[1] and 1 or 0) + (dist[2] and 1 or 0) + (dist[3] and 1 or 0) + (dist[4] and 1 or 0)
	local corner = (dist[1] or dist[3]) and (dist[2] or dist[4])
	r.walls = walls
	r.edge = walls > 0
	r.corner = corner and 1 or r.edge and EDGE_SCORE or 0
	if not r.edge and not home then return r end

	r.fit = FitAngle(spec, snug, normal)
	r.fits = r.fit ~= nil
	if not r.fits then return r end

	-- Not into an egg already there. The probes are brush-only, so they would never see one.
	r.free = not EggsNear(snug + normal * spec.radius, spec.radius * 2)
	if not r.free or home then return r end

	r.unseen = not Watched(from)
	if not r.unseen then return r end

	-- The shell: how much of the view out of the face is closed off, and how near.
	local near, far, sum = 0, 0, 0
	for _, d in ipairs(SHELL) do
		local dir = side * d[1] + other * d[2] + normal * d[3]
		local tr = Brush(from, from + dir * SHELL_FAR)
		local dist = tr.StartSolid and 0 or tr.Fraction * SHELL_FAR
		if not tr.Hit or tr.HitSky then
			far = far + 1
			dist = SHELL_FAR
		elseif dist <= SHELL_NEAR then
			near = near + 1
			r.rays[#r.rays + 1] = tr.HitPos
		end
		sum = sum + dist
	end
	r.shell = near / #SHELL
	r.close = 1 - sum / #SHELL / SHELL_FAR
	r.openview = far / #SHELL

	local roof = Brush(from, from + Vector(0, 0, ROOF_REACH))
	r.roof = (roof.Hit and not roof.HitSky and not roof.StartSolid) and roof.Fraction * ROOF_REACH or -1
	r.covered = r.roof >= 0 and r.roof <= EGG_ROOF

	r.shelter = W_SHELL * r.shell + W_CLOSE * r.close + W_CORNER * r.corner + W_ROOF * (r.covered and 1 or 0)

	-- Exposure: how much of the map can see it. Only worth the nav traces if it could still pass.
	r.exposure = r.openview
	if r.shelter * (1 - EXPOSED * r.exposure) >= SECLUDED then
		r.walkways = Walkways(from)
		if r.walkways then r.exposure = math.max(r.openview, r.walkways) end
	end
	r.seclusion = r.shelter * (1 - EXPOSED * r.exposure)
	r.secluded = r.seclusion >= SECLUDED
	return r
end

-- Whether the spot passes, and a score to rank failures by: seclusion when it got that far,
-- below zero when a hard requirement stopped it first.
local function Verdict(r)
	local hidden = r.home or (r.edge and r.unseen and r.secluded)
	r.ok = (r.clear and r.fits and r.free and hidden) and true or false
	r.score = r.seclusion or (r.unseen == false and -0.5 or -1)
	return r.ok
end

----------------------------------------------------------------------------------------------------
-- Debug output
-- Only with the creature's debug convar on: every spot it tries, with its numbers and what they had to beat.

local PASS_COLOR = Color(0, 255, 140)
local FAIL_COLOR = Color(255, 90, 90)
local NEST_COLOR = Color(0, 220, 255)

-- The world drawings also need developer 1 on the client, since debugoverlay only draws then.
local function Debug(spec)
	spec.cv = spec.cv or GetConVar(spec.debug)
	return spec.cv ~= nil and spec.cv:GetBool()
end

local function Say(ent, msg)
	MsgN(string.format("[egg #%d] %s", ent:EntIndex(), msg))
end

-- Why it failed, in the order the conditions are checked.
local function Why(r)
	local out = {}
	if not r.clear then out[#out + 1] = "open" end
	if r.edge == false then out[#out + 1] = "edge" end
	if r.fits == false then out[#out + 1] = "fit" end
	if r.free == false then out[#out + 1] = "crowded" end
	if r.unseen == false then out[#out + 1] = "watched" end
	if r.seclusion and not r.secluded then out[#out + 1] = "exposed" end
	return #out > 0 and table.concat(out, ",") or "none"
end

local function Num(v, fmt)
	if v == nil then return "-" end
	return string.format(fmt or "%.2f", v)
end

-- Long form for the console, with every number next to the number it has to beat.
local function Report(spec, ent, r, dist)
	local ok = Verdict(r)
	Say(ent, string.format(
		"probe d=%d open=%d (need >=%d) walls=%s/4 fit=%s watched=%s | shell=%s close=%s corner=%s (walls %s/4) roof=%s"
			.. " shelter=%s | openview=%s walkways=%s -> seclusion=%s (need >=%.2f) -> %s%s",
		math.floor(dist or 0),
		math.floor(r.open), spec.open,
		Num(r.walls, "%d"),
		r.fits == nil and "-" or (r.fits and "yes" or "no"),
		r.unseen == nil and "-" or (r.unseen and "no" or "YES"),
		Num(r.shell), Num(r.close), Num(r.corner), Num(r.walls, "%d"),
		r.roof and (r.roof >= 0 and string.format("%d", math.floor(r.roof)) or "none") or "-",
		Num(r.shelter), Num(r.openview), Num(r.walkways), Num(r.seclusion), SECLUDED,
		ok and "PASS" or "FAIL", ok and "" or " on " .. Why(r)
	))
end

-- Short form for the world overlay: the same numbers, colour says pass or fail.
local function Tag(r, dist)
	return string.format("d%d sec%s/%.2f shell%s corner%s exp%s",
		math.floor(dist or 0), Num(r.seclusion), SECLUDED, Num(r.shell), Num(r.corner), Num(r.exposure))
end

local function DrawProbe(r, tag)
	Verdict(r)
	local life = NEST_GAP + 0.5
	local col = r.ok and PASS_COLOR or FAIL_COLOR
	debugoverlay.Box(r.at, -Vector(1, 1, 1), Vector(1, 1, 1), life, col)
	debugoverlay.Line(r.at, r.at + r.normal * 8, life, col, true)
	for _, hp in ipairs(r.rays) do debugoverlay.Line(r.at, hp, life, col, true) end
	debugoverlay.Text(r.at + Vector(0, 0, 6), tag .. " " .. Tag(r) .. (r.ok and "" or " [" .. Why(r) .. "]"), life, true)
end

-- The thresholds themselves, so the numbers on the probes can be read without the source.
local function Legend(spec, at, normal)
	debugoverlay.Line(at, at + normal * 8, 3, NEST_COLOR, true)
	debugoverlay.Text(at, string.format("EGG needs: open>=%d, a wall beside it (edge), room to lie flat on solid ground, unwatched, seclusion>=%.2f",
		spec.open, SECLUDED), 3, true)
end

----------------------------------------------------------------------------------------------------
-- Finding spots
-- Faces right around the body, and faces out across the map.

local DIRS = {
	Vector(0, 0, -1), Vector(0, 0, 1),
	Vector(1, 0, 0), Vector(-1, 0, 0),
	Vector(0, 1, 0), Vector(0, -1, 0),
}

-- A face of the world near the body that is good enough for an egg. The body sits height off the
-- surface it walks on, so the probes reach that much further, and a second set runs along the surface
-- under it, where the floor meets the walls and the corners are.
local function Near(spec, ent, home)
	local pos, up, height = spec.Pose(ent)
	local reach = EGG_REACH + height
	local probes = {}
	for _, dir in ipairs(DIRS) do probes[#probes + 1] = { pos, dir, reach } end
	local feet = Brush(pos, pos - up * reach)
	if feet.Hit and not feet.StartSolid then
		local low = feet.HitPos + feet.HitNormal * EGG_REST
		local side, other = Frame(feet.HitNormal)
		for _, dir in ipairs({ side, other, -side, -other, (side + other):GetNormalized(), (side - other):GetNormalized(),
			(other - side):GetNormalized(), (-side - other):GetNormalized() }) do
			probes[#probes + 1] = { low, dir, EGG_REACH + spec.room }
		end
	end
	local debug = Debug(spec)
	for _, p in ipairs(probes) do
		local from, dir, len = p[1], p[2], p[3]
		local tr = Brush(from, from + dir * len)
		if tr.Hit and tr.HitWorld and not tr.StartSolid and not tr.HitSky then
			local normal = tr.HitNormal
			local at = tr.HitPos + normal * EGG_REST
			local r = Measure(spec, at, normal, home)
			local ok = Verdict(r)
			if debug then Report(spec, ent, r, pos:Distance(at)); DrawProbe(r, ok and "walk-by PASS" or "walk-by") end
			if ok then return r.at, normal end
		end
	end
	if debug then Legend(spec, pos + up * 30, up) end
end

-- A secluded face out in the map, visible from the body so there is somewhere to walk to. This is
-- the difference between hunting for a nest and happening to wander past one.
local function Far(spec, ent)
	local pos, up = spec.Pose(ent)
	local from = pos + up * 8
	local bestR, faces = nil, 0
	local debug = Debug(spec)
	for _ = 1, NEST_TRIES do
		local dir = VectorRand():GetNormalized()
		dir.z = dir.z * 0.7
		local tr = Brush(from, from + dir:GetNormalized() * math.Rand(NEST_MIN, NEST_RANGE))
		if tr.Hit and tr.HitWorld and not tr.StartSolid and not tr.HitSky then
			faces = faces + 1
			local normal = tr.HitNormal
			local at = tr.HitPos + normal * EGG_REST
			if not Brush(from, at + normal * 3).Hit then
				local r = Measure(spec, at, normal)
				local ok = Verdict(r)
				if debug then Report(spec, ent, r, from:Distance(at)); DrawProbe(r, ok and "nest PASS" or "nest") end
				if ok then return r.at, normal end
				if not bestR or r.score > bestR.score then bestR = r end
			end
		end
	end
	if debug then
		Say(ent, string.format("search: %d probes, %d world faces, best %.2f%s",
			NEST_TRIES, faces, bestR and bestR.score or 0,
			bestR and (" (" .. Tag(bestR, 0) .. ")") or ""))
		if bestR then DrawProbe(bestR, "best") end
		Legend(spec, from, up)
	end
end

----------------------------------------------------------------------------------------------------
-- Planting
-- The last check and the egg itself, wherever the spot came from.

-- home: laying at its own nest, which only needs room. Otherwise it founds a nest here, its new home.
local function LayAt(spec, ent, at, normal, home)
	local r = Measure(spec, at, normal, home)
	local debug = Debug(spec)
	if debug then Report(spec, ent, r, spec.Pose(ent):Distance(at)) end
	if not Verdict(r) then
		if debug then Say(ent, "refused at the last check") end
		return false
	end
	local egg = ents.Create(spec.egg)
	if not IsValid(egg) then return false end
	egg:SetPos(r.at + normal * spec.radius)
	egg:SetAngles(r.fit)
	egg.SpawnNormal = normal
	if not home then ent.Home = r.at end
	egg.NestPos = ent.Home
	egg:Spawn()
	egg:Activate()
	-- A laid egg belongs to whoever owns the creature that laid it, if anyone does, so it gets cleaned
	-- up with their props too. Laid by a map creature there is no creator and nothing to record.
	local maker = ent:GetCreator()
	if IsValid(maker) then egg:SetCreator(maker) end
	if spec.Laid then spec.Laid(ent, egg) end
	ent.EggReady = false
	ent.EggGoal = nil
	ent:EmitSound("physics/flesh/flesh_squishy_impact_hard3.wav", 65, math.Rand(90, 105))
	if debug then Say(ent, "egg planted") end
	return true
end

local function LayHere(spec, ent, home)
	local at, normal = Near(spec, ent, home)
	if not at then return false end
	return LayAt(spec, ent, at, normal, home)
end

----------------------------------------------------------------------------------------------------
-- Going home
-- A creature with a nest lays there, and only founds another once that one is lost.

local function LoseHome(spec, ent, why)
	if Debug(spec) then Say(ent, "giving up on home: " .. why) end
	ent.Home, ent.HomeBy, ent.HomeMisses = nil, nil, nil
end

local function MissHome(spec, ent, why)
	ent.HomeMisses = (ent.HomeMisses or 0) + 1
	if ent.HomeMisses >= HOME_MISSES then LoseHome(spec, ent, why) end
end

-- Walks home, and lays there once close. Returns true while it is walking, like EggSeek.
local function GoHome(spec, ent, now, ...)
	local home = ent.Home
	local pos, _, height = spec.Pose(ent)
	if pos:Distance(home) >= EGG_LAY_RANGE + height then
		ent.HomeBy = ent.HomeBy or now + HOME_HOLD
		if now > ent.HomeBy then
			ent.HomeBy = nil
			MissHome(spec, ent, "can't get there")
			if not ent.Home then return false end
		end
		spec.Walk(ent, home, ...)
		return true
	end
	ent.HomeBy = nil
	-- Found and cleared out: someone can see it and none of its eggs are left.
	if not EggsNear(home, NEST_SPREAD) and Watched(home) then
		LoseHome(spec, ent, "nest destroyed")
		return false
	end
	if now < (ent.NextEgg or 0) then return false end
	ent.NextEgg = now + EGG_SCAN
	if LayHere(spec, ent, true) then
		ent.HomeMisses = nil
		return false
	end
	MissHome(spec, ent, "no room at the nest")
	return false
end

----------------------------------------------------------------------------------------------------
-- Installing
-- Puts the entry points on the creature's ENT. Everything above reads spec, the table given here.

function Nest.Install(ENT, spec)
	spec.room = spec.radius + 1            -- room it needs from a wall, a hair past its shell
	spec.open = spec.radius * 2            -- clear space in front of the face, as thick as the egg
	spec.openReach = spec.open + 24

	-- Founds a nest wherever it is walking past a good spot. A creature with a home lays there instead.
	function ENT:EggCheck(now)
		if not spec.Enabled() or not self.EggReady or self.Home then return end
		if now < (self.NextEgg or 0) then return end
		self.NextEgg = now + EGG_SCAN
		if spec.Busy(self) then return end
		LayHere(spec, self)
	end

	-- While the egg is ready: walk home, or at a nest it already chose, or pick a new one every so often.
	-- Returns true when it is walking there, so the creature leaves its own wandering alone this time.
	-- Anything after now is handed on to spec.Walk.
	-- Busy keeps the nest it chose, so it walks on to it once it is free. At the cap it keeps the urge
	-- and lays once there is room again.
	function ENT:EggSeek(now, ...)
		if not spec.Enabled() or not self.EggReady then
			self.EggGoal = nil
			return false
		end
		local hold = spec.Busy(self)
		if hold then
			if Debug(spec) and self.EggNote ~= hold then
				self.EggNote = hold
				Say(self, "ready, but holding off: " .. hold)
			end
			return false
		end
		self.EggNote = nil
		if self.Home then return GoHome(spec, self, now, ...) end

		local pos, up, height = spec.Pose(self)
		local goal = self.EggGoal
		if goal then
			local d = pos:Distance(goal.pos)
			if d < EGG_LAY_RANGE + height then
				if Debug(spec) then Say(self, string.format("arrived at nest d=%d, planting", math.floor(d))) end
				LayAt(spec, self, goal.pos, goal.normal)
				self.EggGoal = nil
				return false
			elseif now > goal.expires then
				if Debug(spec) then Say(self, string.format("giving up on nest after %ds at d=%d", NEST_HOLD, math.floor(d))) end
				self.EggGoal = nil
			end
		end

		if not self.EggGoal then
			if now < (self.NextNest or 0) then return false end
			local at, normal = Far(spec, self)
			if not at then
				-- Nowhere to lay. A map with no suitable spot never gets one, so waiting the same 1.5
				-- seconds and probing again would search for the rest of the round: back off further each
				-- time, up to a minute or so between tries.
				local misses = math.min((self.NestMisses or 0) + 1, 6)
				self.NestMisses = misses
				self.NextNest = now + NEST_GAP * 2 ^ misses
				if Debug(spec) then
					Say(self, string.format("no nest anywhere, backing off %ds (%d misses)",
						math.floor(NEST_GAP * 2 ^ misses), misses))
				end
				return false
			end
			self.NestMisses = 0
			self.NextNest = now + NEST_GAP
			self.EggGoal = { pos = at, normal = normal, expires = now + NEST_HOLD }
			if Debug(spec) then
				local d = pos:Distance(at)
				Say(self, string.format("nest chosen d=%d, walking to it", math.floor(d)))
				debugoverlay.Line(pos, at, NEST_GAP + 0.5, NEST_COLOR, true)
				debugoverlay.Text(pos + up * 40, string.format("EGG -> nest d=%d", math.floor(d)), NEST_GAP + 0.5, true)
			end
		end

		spec.Walk(self, self.EggGoal.pos, ...)
		return true
	end
end
