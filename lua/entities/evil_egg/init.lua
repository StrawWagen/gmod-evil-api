AddCSLuaFile("shared.lua")
AddCSLuaFile("cl_init.lua")
include("shared.lua")

-- A physics prop that hatches into a creature. Laid on a floor it settles like any other object. Laid
-- on a wall or ceiling it is glued in place (motion off) until something knocks it loose: a hit, a
-- shot, the gravity gun or the physics gun. After that it is a loose prop that rolls, can be carried
-- and thrown, and breaks if it is slammed hard enough or runs out of health.
-- Near its time it cracks, faster and faster, then hatches and splatters the nest round it. Broken
-- before then, it bursts, spills a few bones, and leaves whatever was growing inside.
--
-- A creature's egg sets ENT.Base = "evil_egg", the fields under Tuning, and the methods under Filled
-- in by each egg. Think, at the bottom, is what hatches it. Everything else answers something done to it.

----------------------------------------------------------------------------------------------------
-- Tuning
-- Each egg overrides what it needs. Times are in seconds.

ENT.EggHealth = 10
ENT.EggMass = 30
ENT.ShellSurface = "Watermelon" -- its physics surface, for the engine's own bump and bullet sounds
-- Played when it is hit and holds. Picked at random.
ENT.KnockSounds = {
	"physics/flesh/flesh_impact_bullet1.wav", "physics/flesh/flesh_impact_bullet2.wav",
	"physics/flesh/flesh_impact_bullet3.wav", "physics/flesh/flesh_impact_bullet4.wav",
	"physics/flesh/flesh_impact_bullet5.wav",
}
ENT.NeverGlues = false  -- for an egg that is only ever placed or carried, never laid up a wall
ENT.HurtSpeed = 220     -- impact speed that starts to hurt it
ENT.ImpactDamage = 0.05 -- health lost per unit of speed over HurtSpeed. 10 health splits at 420
ENT.CrackingFor = 10    -- how long it cracks before it hatches
ENT.HatchRetry = 2      -- between tries, while the population is full or HatchSpot finds no room
-- Painted round the nest as it hatches, from the server, so they land even with nobody near.
ENT.HatchDecals = { "YellowBlood", "YellowBlood", "Impact.Antlion" }
ENT.HatchDecalCount = 12

----------------------------------------------------------------------------------------------------
-- Filled in by each egg

-- Seconds from when it is made until it hatches.
function ENT:EggTime() return 60 end

-- Its own creature, which climbs about its eggs without knocking them down.
function ENT:IsKin(ent) return false end

-- Whether the creature's population is full. It holds the hatch back and stops the cracking.
function ENT:AtCap() return false end

-- Where it hatches, given the way out. Its middle: whatever was inside fits where the egg was.
-- Nil holds the hatch back for HatchRetry.
function ENT:HatchSpot(normal) return self:WorldSpaceCenter() end

-- Whatever hatches, at at, standing on normal. Returns it, so the hatch splatter misses it.
function ENT:HatchOut(at, normal) end

-- Whatever was growing inside, broken open early at pos. up is the way out of the shell.
function ENT:BreakOut(pos, up) end

-- Once, just before it goes, hatched or broken.
function ENT:OnEggGone() end

-- Each crack. Return true to keep it from wobbling.
function ENT:OnCrack() end

----------------------------------------------------------------------------------------------------
-- Setup
-- Laid by a creature (Evil.Nest) or placed from the spawn menu.

local GLUE_DOT = 0.7 -- surfaces flatter than this (normal.z) are floors; anything else glues

function ENT:Initialize()
	self:SetModel(self.Model)
	self:SetMoveType(MOVETYPE_VPHYSICS)
	self:PhysicsInit(SOLID_VPHYSICS)
	self:SetHealth(self.EggHealth)
	self:SetMaxHealth(self.EggHealth)
	self:SetSaveValue("m_takedamage", 2)

	local normal = self.SpawnNormal or Vector(0, 0, 1)
	if normal:LengthSqr() < 1e-4 then normal = Vector(0, 0, 1) end
	normal = normal:GetNormalized()
	self.LaidNormal = normal

	local phys = self:GetPhysicsObject()
	if IsValid(phys) then
		phys:SetMass(self.EggMass)
		phys:SetMaterial(self.ShellSurface)
		if not self.NeverGlues and normal.z < GLUE_DOT then
			self.Glued = true
			phys:EnableMotion(false)
			-- A frozen prop gets no collision callback from players walking into it, so it
			-- notices touches through its bounds instead while it is stuck up.
			self:SetTrigger(true)
		else
			phys:Wake()
		end
	end

	self.HatchAt = CurTime() + math.max(1, self:EggTime())
end

-- Placed from the spawn menu: on whatever was aimed at, lying flat on it and turned to face the
-- player. Initialize glues it in place when that is a wall or ceiling, the same as a laid egg.
function ENT:SpawnFunction(ply, tr, class)
	if not tr.Hit then return end
	local normal = tr.HitNormal
	local fwd = ply:GetAimVector()
	fwd = fwd - normal * fwd:Dot(normal)
	if fwd:LengthSqr() < 1e-4 then fwd = normal:Angle():Up() end
	fwd:Normalize()
	local ent = ents.Create(class)
	if not IsValid(ent) then return end
	ent:SetPos(tr.HitPos + normal * (self.EggRest + 1))
	ent:SetAngles(fwd:AngleEx(normal))
	ent.SpawnNormal = normal
	-- Creatures that answer to a player, like the crawler, read this off the egg they hatch from.
	ent.Master = ply
	ent:Spawn()
	ent:Activate()
	-- Tied to whoever placed it, by creator. SetOwner would write the engine's own m_hOwnerEntity, the
	-- field the physics side of the engine keeps for a physics entity, and that is what cost the snake
	-- egg its collisions; SetCreator is GMod's who-made-this, which is all undo and cleanup need.
	ent:SetCreator(ply)
	undo.Create(class)
	undo.AddEntity(ent)
	undo.SetPlayer(ply)
	ply:AddCleanup("props", ent)
	return ent
end

----------------------------------------------------------------------------------------------------
-- Feeding
-- A bone touching the egg feeds it: the egg draws it in and takes FEED seconds off its gestation.

local FEED = 30
local SWALLOW = 0.3 -- seconds the bone takes to sink into the shell
local SWALLOW_SCALE = 0.2 -- how small it has shrunk by the time it is gone
local FEEDS = {
	["models/gibs/hgibs.mdl"] = true,
	["models/gibs/hgibs_rib.mdl"] = true,
	["models/gibs/hgibs_scapula.mdl"] = true,
	["models/gibs/hgibs_spine.mdl"] = true,
}

-- Draws a bone in: it stops colliding, slides to the egg's middle while shrinking, then is gone.
local function Swallow(egg, bone)
	local phys = bone:GetPhysicsObject()
	if IsValid(phys) then phys:EnableMotion(false) end
	bone:SetNotSolid(true)
	local from, start = bone:GetPos(), CurTime()
	local id = "EvilEggSwallow" .. bone:EntIndex()
	timer.Create(id, 0, 0, function()
		if not IsValid(bone) then timer.Remove(id) return end
		local t = IsValid(egg) and math.min(1, (CurTime() - start) / SWALLOW) or 1
		if IsValid(egg) then
			bone:SetPos(LerpVector(t, from, egg:WorldSpaceCenter()))
			bone:SetModelScale(Lerp(t, 1, SWALLOW_SCALE), 0)
		end
		if t >= 1 then
			timer.Remove(id)
			bone:Remove()
		end
	end)
end

-- A bone that touches it gets taken into the egg and brings the hatch closer.
function ENT:Feed(bone)
	if not IsValid(bone) or bone.EvilEggFed then return end
	if not FEEDS[string.lower(bone:GetModel() or "")] then return end
	bone.EvilEggFed = true
	self.HatchAt = self.HatchAt - FEED
	self:EmitSound("physics/flesh/flesh_squishy_impact_hard" .. math.random(1, 4) .. ".wav", 65, math.Rand(90, 110))
	-- Changing a prop's collisions is not allowed inside the collision callback, so wait a tick.
	timer.Simple(0, function()
		if IsValid(bone) then Swallow(self, bone) end
	end)
end

----------------------------------------------------------------------------------------------------
-- Knocking it loose
-- A glued egg comes off its wall when bumped, hit or grabbed.

local DROP_PUSH = 40 -- speed it comes off the wall or ceiling with, away from the surface

-- Off the wall and into the world as a loose prop.
function ENT:Unglue()
	if not self.Glued then return end
	self.Glued = false
	self:SetTrigger(false)
	local phys = self:GetPhysicsObject()
	if IsValid(phys) then
		phys:EnableMotion(true)
		phys:Wake()
		-- A little shove off the surface so it drops instead of sliding down the wall.
		phys:SetVelocity(self.LaidNormal * DROP_PUSH)
	end
end

-- Anything bumping a stuck egg knocks it down, except its own kind.
function ENT:StartTouch(ent)
	if not self.Glued or not IsValid(ent) or self:IsKin(ent) then return end
	timer.Simple(0, function() if IsValid(self) then self:Unglue() end end)
end

-- Picked up with either gun, it comes off whatever it was stuck to. These run once the pickup has
-- actually happened, so a pickup refused by prop protection leaves it where it is.
function ENT:GravGunPunt() self:Unglue() return true end

hook.Add("OnPhysgunPickup", "EvilEggUnglue", function(_, ent)
	if IsValid(ent) and ent.IsEvilEgg then ent:Unglue() end
end)
hook.Add("GravGunOnPickedUp", "EvilEggUnglue", function(_, ent)
	if IsValid(ent) and ent.IsEvilEgg then ent:Unglue() end
end)

----------------------------------------------------------------------------------------------------
-- Breaking
-- A burst of goop and shell in front of whoever broke it, a few bones, and what was inside.

local SKULL = "models/Gibs/HGIBS.mdl"
local RIB = "models/Gibs/HGIBS_rib.mdl"
local SPINE = "models/Gibs/HGIBS_spine.mdl"
-- Always spilled: the skull, a rib and a spine. Then a few more picked from BONES.
local ALWAYS = { SKULL, RIB, SPINE }
local BONES = { RIB, RIB, SPINE, "models/Gibs/HGIBS_scapula.mdl" }
local BONE_MIN, BONE_MAX = 1, 2 -- extra bones on top of ALWAYS

-- Bones are plain props dropped on the map, so nothing removes them on its own. Without a timer every
-- broken egg leaves a handful lying about for the rest of the round.
local BONE_LIFE = 120 -- seconds a spilled bone stays before it is cleaned up

-- The burst effect reads the shell off the egg, so the egg stays, hidden, until it has arrived.
local BURST_KEEP = 0.5

local BREAK_SOUNDS = {
	{ "physics/flesh/flesh_bloody_break.wav", 75 },
	{ "phx/eggcrack.wav", 75 },
	{ "npc/antlion_grub/agrub_squish2.wav", 70 },
}

-- One bone flung out of the shell. It is an ordinary prop, so it goes on a timer.
local function Bone(model, pos, vel)
	local bone = ents.Create("prop_physics")
	if not IsValid(bone) then return end
	bone:SetModel(model)
	bone:SetPos(pos)
	bone:SetAngles(AngleRand())
	bone:Spawn()
	bone:Activate()
	local phys = bone:GetPhysicsObject()
	if IsValid(phys) then
		phys:Wake()
		phys:SetVelocity(vel)
		phys:AddAngleVelocity(VectorRand() * 300)
	end
	SafeRemoveEntityDelayed(bone, BONE_LIFE)
end

function ENT:Break()
	if self.Broken or self.Hatched then return end
	self.Broken = true
	self:OnEggGone()
	local pos = self:WorldSpaceCenter()
	local up = self.Glued and self.LaidNormal or Vector(0, 0, 1)

	local fx = EffectData()
	fx:SetOrigin(pos)
	fx:SetNormal(up)
	fx:SetAngles(self:GetAngles())
	fx:SetRadius(self.EggRest)
	fx:SetColor(self.Blood)
	fx:SetEntity(self)
	util.Effect("evil_egg_burst", fx, true, true)
	for _, s in ipairs(BREAK_SOUNDS) do self:EmitSound(s[1], s[2], math.Rand(90, 110)) end

	-- Out of the way first, so nothing spawned below starts inside the shell.
	self:SetNotSolid(true)
	self:SetNoDraw(true)

	local models = { unpack(ALWAYS) }
	for _ = 1, math.random(BONE_MIN, BONE_MAX) do models[#models + 1] = BONES[math.random(#BONES)] end
	for _, model in ipairs(models) do
		local out = (VectorRand() + up):GetNormalized()
		Bone(model, pos + out * self.EggRest * 0.6, out * math.Rand(80, 180))
	end
	self:BreakOut(pos, up)
	SafeRemoveEntityDelayed(self, BURST_KEEP)
end

----------------------------------------------------------------------------------------------------
-- Damage
-- Shots, hits and hard landings, all of which knock it loose and can break it.

function ENT:Knock()
	local sounds = self.KnockSounds
	if sounds then self:EmitSound(sounds[math.random(#sounds)], 65, math.Rand(95, 120)) end
end

function ENT:OnTakeDamage(dmg)
	if self.Broken or self.Hatched then return end
	self:Unglue()
	self:TakePhysicsDamage(dmg)
	self:SetHealth(self:Health() - dmg:GetDamage())
	if self:Health() <= 0 then
		self:Break()
		return dmg
	end
	self:Knock()
	return dmg
end

function ENT:PhysicsCollide(data)
	if self.Broken or self.Hatched then return end
	self:Feed(data.HitEntity)
	-- A prop or anything else thrown at it knocks it loose. Motion cannot change inside this callback.
	if self.Glued and IsValid(data.HitEntity) and not self:IsKin(data.HitEntity) then
		timer.Simple(0, function() if IsValid(self) then self:Unglue() end end)
	end
	local over = data.Speed - self.HurtSpeed
	if over <= 0 then return end
	self:SetHealth(self:Health() - over * self.ImpactDamage)
	if self:Health() <= 0 then
		-- Breaking spawns props, which the physics engine does not allow inside a collision callback.
		timer.Simple(0, function() if IsValid(self) then self:Break() end end)
		return
	end
	self:Knock()
end

----------------------------------------------------------------------------------------------------
-- Cracking
-- The warning, over the last CrackingFor seconds: cracks that come faster as it gets close, and a
-- wobble each time when it is loose. A glued egg is frozen to its wall, and waking it would drop it.

local CRACK_SOUNDS = {
	"npc/barnacle/neck_snap1.wav",
	"npc/barnacle/neck_snap2.wav",
	"npc/barnacle/barnacle_crunch3.wav",
}
local CRACK_GAP = { 2, 0.4 } -- seconds between cracks, as it starts cracking and just before it hatches
local WOBBLE = 150           -- how hard each crack spins it

function ENT:Crack(left, now)
	if now < (self.NextCrack or 0) then return end
	self.NextCrack = now + math.Remap(left, self.CrackingFor, 0, CRACK_GAP[1], CRACK_GAP[2]) * math.Rand(0.75, 1.25)
	self:EmitSound(CRACK_SOUNDS[math.random(#CRACK_SOUNDS)], 70, math.random(90, 110))
	if self:OnCrack() or self.Glued then return end
	local phys = self:GetPhysicsObject()
	if not IsValid(phys) then return end
	phys:Wake()
	phys:AddAngleVelocity(VectorRand() * WOBBLE)
end

----------------------------------------------------------------------------------------------------
-- Hatching
-- Out comes the creature, and the nest gets splattered.

local SPLAT_REACH = 3   -- how far the hatch splatter reaches, in egg radii
local SPLAT_DOWN = 0.7  -- share of the splats thrown at the surface it rests on, the rest anywhere

-- Paints the nest. util.Decal from the server reaches every player, near or not.
function ENT:Splatter(normal, born)
	local pos = self:WorldSpaceCenter()
	local reach = self.EggRest * SPLAT_REACH
	local names, count = self.HatchDecals, self.HatchDecalCount
	local filter = { self, born }
	for i = 1, count do
		local dir = VectorRand():GetNormalized()
		if i <= count * SPLAT_DOWN then dir = (dir * 0.6 - normal):GetNormalized() end
		util.Decal(names[math.random(#names)], pos, pos + dir * reach, filter)
	end
end

function ENT:Hatch()
	if self.Broken or self.Hatched then return end
	-- Too many about: stay an egg, quiet, and check again shortly.
	if self:AtCap() then
		self.CapHeld = true
		self.HatchAt = CurTime() + self.HatchRetry
		return
	end
	-- Still glued: hatch out the way it was laid. Loose: out of the top, wherever it ended up.
	local normal = self.Glued and self.LaidNormal or Vector(0, 0, 1)
	local at = self:HatchSpot(normal)
	if not at then
		self.HatchAt = CurTime() + self.HatchRetry
		return
	end
	self.Hatched = true
	self:OnEggGone()
	self:SetNotSolid(true)
	local born = self:HatchOut(at, normal)
	self:Splatter(normal, IsValid(born) and born or nil)
	self:EmitSound("npc/barnacle/barnacle_tongue_pull1.wav", 70, 85)
	self:EmitSound("npc/antlion_grub/agrub_squish" .. math.random(1, 3) .. ".wav", 70, math.Rand(80, 95))
	SafeRemoveEntity(self)
end

function ENT:Think()
	local now = CurTime()
	if not self.Broken and not self.Hatched then
		local left = self.HatchAt - now
		if left <= 0 then
			self:Hatch()
		elseif left <= self.CrackingFor and not self.CapHeld then
			self:Crack(left, now)
		end
	end
	self:NextThink(now + 0.1)
	return true
end
