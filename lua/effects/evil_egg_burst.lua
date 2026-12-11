-- An egg broken open in front of someone: big splats on the walls and floor round it, goop flung out,
-- and the shell in pieces. Sent by the base egg's Break (entities/evil_egg/init.lua), which fills in
-- origin, normal (the way out), angles (the egg's), radius (the egg's), colour (its BLOOD_COLOR_) and
-- entity (the egg, kept hidden a moment so its shell material can be read).

-- What each blood colour splats and sprays. Unknown colours bleed yellow, the evil creatures' own.
local BLOODS = {
	[BLOOD_COLOR_YELLOW] = { decals = "decals/yblood", count = 6, color = Color(190, 170, 40) },
	[BLOOD_COLOR_RED] = { decals = "decals/flesh/blood", count = 5, color = Color(110, 10, 10) },
}
for _, blood in pairs(BLOODS) do
	blood.mats = {}
	for i = 1, blood.count do blood.mats[i] = Material(blood.decals .. i) end
end

local function RandomDirection()
	local dir = VectorRand() -- not unit length, VectorRand samples a cube
	dir:Normalize()
	return dir
end

----------------------------------------------------------------------------------------------------
-- Splats
-- Thrown from the middle of the egg, mostly at what it rested on, sized off the egg.

local SPLATS = 10
local SPLAT_REACH = 5    -- in egg radii
local SPLAT_SIZE = 0.1   -- decal scale per unit of egg radius, so an 18 radius egg splats about 1.8
local splatTr = { mask = MASK_SOLID_BRUSHONLY }
local white = Color(255, 255, 255)

local function Splats(pos, up, radius, blood)
	local reach = radius * SPLAT_REACH
	local size = radius * SPLAT_SIZE
	for i = 1, SPLATS do
		local dir = RandomDirection()
		if i <= SPLATS * 0.6 then dir = (dir * 0.6 - up):GetNormalized() end
		splatTr.start = pos
		splatTr.endpos = pos + dir * reach
		local tr = util.TraceLine(splatTr)
		local mat = blood.mats[math.random(#blood.mats)]
		if tr.Hit and not mat:IsError() then
			-- Nearer the egg, bigger splats.
			local s = size * (1.4 - tr.Fraction) * math.Rand(0.7, 1.3)
			util.DecalEx(mat, tr.Entity, tr.HitPos, tr.HitNormal, white, s, s)
		end
	end
end

----------------------------------------------------------------------------------------------------
-- Goop
-- A puff where it split, chunks flung out, and drips that arc and fall.

local gravFall = Vector(0, 0, -600)

local function Goop(pos, up, radius, blood)
	local emitter = ParticleEmitter(pos)
	if not emitter then return end
	local r, g, b = blood.color:Unpack()

	for _ = 1, 10 do
		local p = emitter:Add("effects/blood_core", pos)
		if p then
			local size = radius * math.Rand(0.5, 0.9)
			p:SetVelocity((RandomDirection() + up) * math.Rand(20, 60))
			p:SetDieTime(math.Rand(0.3, 0.6))
			p:SetStartAlpha(230)
			p:SetEndAlpha(0)
			p:SetStartSize(size * 0.4)
			p:SetEndSize(size)
			p:SetRoll(math.Rand(0, 360))
			p:SetRollDelta(math.Rand(-2, 2))
			p:SetColor(r, g, b)
		end
	end

	for _ = 1, 16 do
		local p = emitter:Add("effects/blood_core", pos)
		if p then
			local size = math.Rand(2, 5)
			p:SetVelocity((RandomDirection() + up * 0.8):GetNormalized() * math.Rand(120, 320))
			p:SetDieTime(math.Rand(0.5, 1.2))
			p:SetStartAlpha(255)
			p:SetEndAlpha(0)
			p:SetStartSize(size)
			p:SetEndSize(size * 0.3)
			p:SetRoll(math.Rand(0, 360))
			p:SetGravity(gravFall)
			p:SetColor(r, g, b)
			p:SetCollide(true)
			p:SetBounce(0.1)
		end
	end

	emitter:Finish()
end

----------------------------------------------------------------------------------------------------
-- Shell
-- The PHX egg's six pieces, which share the whole egg's frame: spawned at one origin they make the egg.
-- Scaled up to this egg's size and blown apart, with physics hulls scaled to match, since a model's own
-- collision does not grow with SetModelScale.

local PIECES = {}
for i = 1, 6 do PIECES[i] = "models/props_phx/misc/gibs/egg_piece" .. i .. ".mdl" end
-- The whole PHX egg, from its model's hull: origin at its bottom, 4.7 across and 6 tall.
local PHX_WIDE, PHX_TALL = 4.7, 6.02
local GIB_LIFE = 8   -- seconds a piece lies about
local GIB_FADE = 1   -- the last of those it spends fading out
local GIB_PUSH = { 60, 160 }

-- Each piece's convex hulls, in its own model space, read once from a throwaway prop.
local hulls = {}
local function Hull(prop, model)
	if hulls[model] ~= nil then return hulls[model] end
	local phys = prop:GetPhysicsObject()
	local convexes = IsValid(phys) and phys:GetMeshConvexes()
	local out = false
	if convexes then
		out = {}
		for i, convex in ipairs(convexes) do
			local pts = {}
			for k, v in ipairs(convex) do pts[k] = v.pos end
			out[i] = pts
		end
	end
	hulls[model] = out
	return out
end

local function Scaled(hull, scale)
	local out = {}
	for i, pts in ipairs(hull) do
		local s = {}
		for k, p in ipairs(pts) do s[k] = p * scale end
		out[i] = s
	end
	return out
end

-- Client props all share entity index -1, so the fade timers are told apart by a count instead.
local gibs = 0
local function Fade(prop)
	local start = CurTime() + GIB_LIFE - GIB_FADE
	gibs = gibs + 1
	local id = "EvilEggGib" .. gibs
	timer.Create(id, 0, 0, function()
		if not IsValid(prop) then timer.Remove(id) return end
		local t = (CurTime() - start) / GIB_FADE
		if t < 0 then return end
		if t >= 1 then
			timer.Remove(id)
			prop:Remove()
			return
		end
		prop:SetRenderMode(RENDERMODE_TRANSCOLOR)
		prop:SetColor(Color(255, 255, 255, 255 * (1 - t)))
	end)
end

local function Shell(pos, ang, radius, shell)
	local scale = radius * 2 / ((PHX_WIDE + PHX_TALL) * 0.5)
	-- The pieces' origin is the bottom of the PHX egg, so it goes half its height below the middle.
	local origin = pos - ang:Up() * PHX_TALL * 0.5 * scale
	for _, model in ipairs(PIECES) do
		local prop = ents.CreateClientProp(model)
		if IsValid(prop) then
			prop:SetPos(origin)
			prop:SetAngles(ang)
			prop:Spawn()
			local hull = Hull(prop, model)
			if hull then prop:PhysicsInitMultiConvex(Scaled(hull, scale), "watermelon") end
			prop:SetModelScale(scale, 0)
			if shell then prop:SetMaterial("!" .. shell:GetName()) end
			local phys = prop:GetPhysicsObject()
			if IsValid(phys) then
				local out = phys:LocalToWorld(phys:GetMassCenter()) - pos
				out:Normalize()
				phys:Wake()
				phys:SetVelocity(out * math.Rand(GIB_PUSH[1], GIB_PUSH[2]))
				phys:AddAngleVelocity(VectorRand() * 200)
			end
			Fade(prop)
		end
	end
end

----------------------------------------------------------------------------------------------------

function EFFECT:Init(data)
	local pos, up, ang = data:GetOrigin(), data:GetNormal(), data:GetAngles()
	local radius = data:GetRadius()
	local blood = BLOODS[data:GetColor()] or BLOODS[BLOOD_COLOR_YELLOW]
	local egg = data:GetEntity()
	local shell = IsValid(egg) and egg.EggShell and egg:EggShell() or nil

	Splats(pos, up, radius, blood)
	Goop(pos, up, radius, blood)
	Shell(pos, ang, radius, shell)
end

function EFFECT:Think()
	return false
end

function EFFECT:Render()
end
