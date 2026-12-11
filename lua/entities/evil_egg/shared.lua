-- The egg every evil creature's egg is built on. Start in init.lua: what an egg does, and the methods
-- a creature's egg fills in. cl_init.lua draws the shell from the Shell fields here.
ENT.Type = "anim"
ENT.Base = "base_anim"
ENT.PrintName = "Evil Egg"
ENT.Category = "Syhgma's Evil Entities"
ENT.Spawnable = false
ENT.RenderGroup = RENDERGROUP_OPAQUE
-- Keeps the egg out of duplicator dupes and saves. The duplicator skips any entity that sets this,
-- so a save or a dupe that includes an egg is refused rather than restoring one;
-- setting ent.NoDuplicate on the instance does nothing at all.
ENT.DoNotDuplicate = true

ENT.IsEvilEgg = true

-- A ball with its own collision model and its origin at its centre, so the engine's physics object is
-- the right shape and EggRest is just its radius.
ENT.Model = "models/hunter/misc/sphere075x075.mdl"
ENT.EggRest = 18 -- its radius, confirmed in game: GetModelRadius gives 18.04

ENT.Blood = BLOOD_COLOR_YELLOW -- what it bursts with, for the splats and goop

-- The shell, built once per egg class on the client. A model material, so map light and flashlights
-- land on it. Bump is what makes it look solid; with one it also gets a wet shine and a rim light.
ENT.ShellBase = "vgui/white"
ENT.ShellTint = Vector(1, 1, 1)
ENT.ShellBump = nil
ENT.ShellShine = 4          -- phong exponent, low is a broad dull sheen
ENT.ShellShineBoost = 1
ENT.ShellDetail = nil       -- a second texture blended over the base, for veins and markings
ENT.ShellDetailScale = 1
ENT.ShellDetailBlend = 0.5  -- how strongly the detail shows, 0 to 1
