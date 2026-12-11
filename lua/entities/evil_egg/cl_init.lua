include("shared.lua")

-- The shell is drawn over the model with a material built here from the egg's Shell fields, so nothing
-- from the game is redistributed. Built at first use, one per egg class.
local shells = {}

-- The egg's shell material. Also for anything drawing the egg's model elsewhere, like a carried egg's
-- held model: SetMaterial("!" .. egg:EggShell():GetName()).
function ENT:EggShell()
	local class = self:GetClass()
	local mat = shells[class]
	if not mat then
		local kv = {
			["$basetexture"] = self.ShellBase,
			["$model"] = 1,
			["$halflambert"] = 1,
		}
		if self.ShellBump then
			kv["$bumpmap"] = self.ShellBump
			kv["$phong"] = 1
			kv["$phongexponent"] = self.ShellShine
			kv["$phongboost"] = self.ShellShineBoost
			kv["$phongfresnelranges"] = "[0.2 0.6 1]"
			kv["$rimlight"] = 1
			kv["$rimlightexponent"] = 4
			kv["$rimlightboost"] = 1
		end
		if self.ShellDetail then
			kv["$detail"] = self.ShellDetail
			kv["$detailscale"] = self.ShellDetailScale
			kv["$detailblendmode"] = 0
			kv["$detailblendfactor"] = self.ShellDetailBlend
		end
		mat = CreateMaterial("evil_egg_shell_" .. class, "VertexLitGeneric", kv)
		shells[class] = mat
	end
	-- Set on every use: a tint set before the material is first drawn can be dropped, and the shell
	-- comes out white.
	mat:SetVector("$color2", self.ShellTint)
	return mat
end

function ENT:Draw()
	render.MaterialOverride(self:EggShell())
	self:DrawModel()
	render.MaterialOverride()
end
