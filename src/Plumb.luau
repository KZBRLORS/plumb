--!nonstrict
--[[
	Plumb v1.0.0
	AI-oriented precision modeling library for Roblox Studio (Luau).

	Purpose: let an AI (or a human) describe 3D models declaratively and by
	RELATIONSHIPS (snap / stack / beside / mirror / array) instead of computing
	CFrames by hand, then VERIFY the result with machine-readable reports
	(floating parts, gaps, overlaps, z-fighting, hidden parts) and a textual
	description of the scene that the AI can read to correct itself.

	Install: put this ModuleScript in ReplicatedStorage (name it "Plumb").
	Use:     local Plumb = require(game.ReplicatedStorage.Plumb)
	         print(Plumb.help())

	Conventions (identical to Roblox Studio):
	  * +Y is up. "front" is -Z (LookVector), "back" is +Z, "right" is +X, "left" is -X.
	  * Units are studs. Rotations are degrees, applied like Part.Orientation (Y, then X, then Z).
	  * Every item's "at" is the CENTER of its bounding box, in the parent's space.
	  * Cylinders are described by their real axis (default "Y" = standing up),
	    so their logical size is {diameter, height, diameter}.
]]

local Workspace = game:GetService("Workspace")
local CollectionService = game:GetService("CollectionService")

local Plumb = {}
Plumb.VERSION = "1.0.0"

Plumb.Config = {
	Precision = 1e-4, -- positions and sizes are rounded to this grid (removes float noise)
	Tolerance = 0.01, -- parts closer than this are considered touching
	NearGap = 0.1, -- gaps smaller than this (but > Tolerance) are reported as "almost touching"
	DeepOverlapRatio = 0.5, -- overlap deeper than this fraction of the thinner part is reported
	MaxParts = 1500, -- warn above this part count
	DefaultMaterial = Enum.Material.SmoothPlastic,
	DefaultColor = Color3.fromRGB(163, 162, 165),
	GroundY = nil, -- if set, anything whose bottom is at/below this Y is considered grounded
	Verbose = true, -- print build summaries and reports
	MaxIssuesPerType = 12,
}

---------------------------------------------------------------------------
-- Small utilities
---------------------------------------------------------------------------

local function fail(msg)
	error("[Plumb] " .. tostring(msg), 0)
end

local function log(...)
	if Plumb.Config.Verbose then
		print("[Plumb]", ...)
	end
end

local function normKey(s)
	return string.lower((string.gsub(tostring(s), "[%s_%-]", "")))
end

local function snapNum(x)
	local q = Plumb.Config.Precision
	if q and q > 0 then
		local r = math.round(x / q) * q
		if math.abs(r) < q * 0.5 then
			return 0
		end
		return r
	end
	return x
end

local function cleanV3(v)
	return Vector3.new(snapNum(v.X), snapNum(v.Y), snapNum(v.Z))
end

local function cleanRot(r)
	if math.abs(r) < 1e-7 then
		return 0
	end
	if math.abs(r - 1) < 1e-7 then
		return 1
	end
	if math.abs(r + 1) < 1e-7 then
		return -1
	end
	return r
end

local function cleanCF(cf)
	local x, y, z, r00, r01, r02, r10, r11, r12, r20, r21, r22 = cf:GetComponents()
	return CFrame.new(
		snapNum(x), snapNum(y), snapNum(z),
		cleanRot(r00), cleanRot(r01), cleanRot(r02),
		cleanRot(r10), cleanRot(r11), cleanRot(r12),
		cleanRot(r20), cleanRot(r21), cleanRot(r22)
	)
end

local function absV(v)
	return Vector3.new(math.abs(v.X), math.abs(v.Y), math.abs(v.Z))
end

local function fmtNum(x)
	x = math.round(x * 1000) / 1000
	if x == 0 then
		x = 0
	end
	local s = string.format("%.3f", x)
	s = string.gsub(s, "%.?0+$", "")
	if s == "" or s == "-" then
		s = "0"
	end
	return s
end

local function fmtV3(v)
	return "(" .. fmtNum(v.X) .. ", " .. fmtNum(v.Y) .. ", " .. fmtNum(v.Z) .. ")"
end

local function isInstance(v)
	return typeof(v) == "Instance"
end

local function toV3(v, what, default)
	if v == nil then
		if default ~= nil then
			return default
		end
		fail(("missing vector '%s'"):format(what or "?"))
	end
	local t = typeof(v)
	if t == "Vector3" then
		return v
	elseif t == "number" then
		return Vector3.new(v, v, v)
	elseif t == "CFrame" then
		return v.Position
	elseif t == "table" then
		local x = v[1] or v.x or v.X or 0
		local y = v[2] or v.y or v.Y or 0
		local z = v[3] or v.z or v.Z or 0
		if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then
			fail(("vector '%s' must be {x, y, z} numbers"):format(what or "?"))
		end
		return Vector3.new(x, y, z)
	end
	fail(("cannot convert %s to Vector3 for '%s'"):format(t, what or "?"))
end

local function rotCF(r)
	if r == nil then
		return CFrame.identity
	end
	local t = typeof(r)
	if t == "number" then
		return CFrame.fromOrientation(0, math.rad(r), 0)
	elseif t == "CFrame" then
		return r.Rotation
	end
	local v = toV3(r, "rot")
	return CFrame.fromOrientation(math.rad(v.X), math.rad(v.Y), math.rad(v.Z))
end

local function toCF(v)
	if v == nil then
		return CFrame.identity
	end
	local t = typeof(v)
	if t == "CFrame" then
		return v
	elseif t == "Instance" then
		if v:IsA("BasePart") then
			return v.CFrame
		elseif v:IsA("Model") then
			return v:GetPivot()
		end
	end
	return CFrame.new(toV3(v, "origin"))
end

local function axisName(a, default)
	local s = string.upper(tostring(a or default or "Y"))
	s = string.gsub(s, "[^XYZ]", "")
	if s ~= "X" and s ~= "Y" and s ~= "Z" then
		fail(("axis must be \"X\", \"Y\" or \"Z\" (got %s)"):format(tostring(a)))
	end
	return s
end

local AXIS_INDEX = { X = 1, Y = 2, Z = 3 }

local function vecComp(v, i)
	if i == 1 then
		return v.X
	elseif i == 2 then
		return v.Y
	end
	return v.Z
end

---------------------------------------------------------------------------
-- Colors, materials, styles
---------------------------------------------------------------------------

local PALETTE = {
	white = "#F2F3F3", offwhite = "#E8E4DA", black = "#1B1B1F", gray = "#A3A2A5", grey = "#A3A2A5",
	lightgray = "#C7C8CA", darkgray = "#5B5D61", red = "#C4281C", darkred = "#7B2E2F",
	orange = "#DA8541", yellow = "#F5CD30", gold = "#D4AF37", green = "#4B974B",
	darkgreen = "#27462D", lime = "#A4BD47", blue = "#0D69AC", lightblue = "#80BBDB",
	navy = "#1F2F5C", cyan = "#12EED4", teal = "#2A8C8C", purple = "#6B327C", pink = "#FF66CC",
	brown = "#7C5C46", wood = "#A0734D", darkwood = "#5C4033", lightwood = "#C8A07A",
	sand = "#E1C699", stone = "#8A8A8A", brick = "#9C4A3B", concrete = "#9E9E9E",
	grass = "#5A8C3A", leaf = "#3F7D3A", leaves = "#3F7D3A", water = "#3A7BD5",
	glass = "#A3D5F2", metal = "#B0B4B8", steel = "#7D8288", iron = "#5E6166", copper = "#B87333",
	roof = "#6E3B2E", plaster = "#E6DCC8", skin = "#EAB892", dirt = "#6B4F32", snow = "#F5F8FA",
}
Plumb.Palette = PALETTE

local materialCache = {}
local function resolveMaterial(m)
	if typeof(m) == "EnumItem" then
		return m
	end
	if type(m) ~= "string" then
		fail("material must be a string or Enum.Material")
	end
	local key = normKey(m)
	if materialCache[key] then
		return materialCache[key]
	end
	for _, item in ipairs(Enum.Material:GetEnumItems()) do
		if string.lower(item.Name) == key then
			materialCache[key] = item
			return item
		end
	end
	fail(("unknown material \"%s\". Examples: SmoothPlastic, Plastic, Wood, WoodPlanks, Brick, Concrete, Glass, Metal, "
		.. "DiamondPlate, Slate, Marble, Granite, Cobblestone, Grass, Sand, Fabric, Neon, Plaster, "
		.. "RoofShingles, ClayRoofTiles, CeramicTiles, Asphalt, Pavement, Rock, Ice, Foil"):format(m))
end

local function resolveColor(c)
	local t = typeof(c)
	if t == "Color3" then
		return c
	elseif t == "BrickColor" then
		return c.Color
	elseif t == "table" then
		local r = c[1] or c.r or c.R or 0
		local g = c[2] or c.g or c.G or 0
		local b = c[3] or c.b or c.B or 0
		if r > 1 or g > 1 or b > 1 then
			return Color3.fromRGB(r, g, b)
		end
		return Color3.new(r, g, b)
	elseif t == "string" then
		if string.sub(c, 1, 1) == "#" then
			return Color3.fromHex(c)
		end
		if string.match(c, "^%x%x%x%x%x%x$") then
			return Color3.fromHex(c)
		end
		local key = normKey(c)
		if PALETTE[key] then
			return Color3.fromHex(PALETTE[key])
		end
		local ok, bc = pcall(BrickColor.new, c)
		if ok and bc and string.lower(bc.Name) == string.lower(c) then
			return bc.Color
		end
		local names = {}
		for k in pairs(PALETTE) do
			table.insert(names, k)
		end
		table.sort(names)
		fail(("unknown color \"%s\". Use \"#RRGGBB\", {r,g,b} (0-255), a BrickColor name, or: %s")
			:format(c, table.concat(names, ", ")))
	end
	fail("invalid color value: " .. tostring(c))
end

Plumb.resolveColor = resolveColor
Plumb.resolveMaterial = resolveMaterial

-- Built-in styles. A style is a named bundle of visual properties.
Plumb.Styles = {
	wood = { material = "WoodPlanks", color = "wood" },
	darkwood = { material = "Wood", color = "darkwood" },
	lightwood = { material = "Wood", color = "lightwood" },
	brick = { material = "Brick", color = "brick" },
	concrete = { material = "Concrete", color = "concrete" },
	stone = { material = "Slate", color = "stone" },
	cobblestone = { material = "Cobblestone", color = "stone" },
	plaster = { material = "Plaster", color = "plaster" },
	glass = { material = "Glass", color = "glass", transparency = 0.5 },
	metal = { material = "Metal", color = "metal" },
	steel = { material = "DiamondPlate", color = "steel" },
	roof = { material = "RoofShingles", color = "roof" },
	tiles = { material = "ClayRoofTiles", color = "brick" },
	grass = { material = "Grass", color = "grass" },
	leaves = { material = "Grass", color = "leaf" },
	sand = { material = "Sand", color = "sand" },
	water = { material = "Glass", color = "water", transparency = 0.35 },
	fabric = { material = "Fabric", color = "offwhite" },
	neon = { material = "Neon", color = "cyan" },
	plastic = { material = "SmoothPlastic", color = "gray" },
}

local PROP_KEYS = {
	"material", "color", "transparency", "reflectance", "canCollide", "castShadow",
	"anchored", "massless", "canQuery", "canTouch", "materialVariant", "tags", "attributes",
}

local function mergeProps(...)
	local out = {}
	local args = table.pack(...)
	for i = 1, args.n do
		local src = args[i]
		if type(src) == "table" then
			for _, k in ipairs(PROP_KEYS) do
				if src[k] ~= nil then
					out[k] = src[k]
				end
			end
		end
	end
	return out
end

local function applyProps(p, props)
	p.Anchored = true
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Material = Plumb.Config.DefaultMaterial
	p.Color = Plumb.Config.DefaultColor
	if not props then
		return
	end
	if props.material ~= nil then
		p.Material = resolveMaterial(props.material)
	end
	if props.color ~= nil then
		p.Color = resolveColor(props.color)
	end
	if props.materialVariant ~= nil then
		p.MaterialVariant = props.materialVariant
	end
	if props.transparency ~= nil then
		p.Transparency = props.transparency
	end
	if props.reflectance ~= nil then
		p.Reflectance = props.reflectance
	end
	if props.anchored ~= nil then
		p.Anchored = props.anchored
	end
	if props.canCollide ~= nil then
		p.CanCollide = props.canCollide
	end
	if props.castShadow ~= nil then
		p.CastShadow = props.castShadow
	end
	if props.massless ~= nil then
		p.Massless = props.massless
	end
	if props.canQuery ~= nil then
		p.CanQuery = props.canQuery
	end
	if props.canTouch ~= nil then
		p.CanTouch = props.canTouch
	end
	if type(props.attributes) == "table" then
		for k, v in pairs(props.attributes) do
			p:SetAttribute(k, v)
		end
	end
	if type(props.tags) == "table" then
		for _, tag in ipairs(props.tags) do
			CollectionService:AddTag(p, tag)
		end
	elseif type(props.tags) == "string" then
		CollectionService:AddTag(p, props.tags)
	end
end

local function applyPropsToAll(inst, props)
	-- only re-applies explicitly given props (used by Copy)
	local list = {}
	if inst:IsA("BasePart") then
		list = { inst }
	end
	for _, d in ipairs(inst:GetDescendants()) do
		if d:IsA("BasePart") then
			table.insert(list, d)
		end
	end
	for _, p in ipairs(list) do
		if props.material ~= nil then
			p.Material = resolveMaterial(props.material)
		end
		if props.color ~= nil then
			p.Color = resolveColor(props.color)
		end
		if props.transparency ~= nil then
			p.Transparency = props.transparency
		end
	end
end

---------------------------------------------------------------------------
-- Frames & anchors
---------------------------------------------------------------------------

-- Rotation that maps a Roblox cylinder (axis = local X) to a logical axis.
local CYL_ROT = {
	X = CFrame.identity,
	Y = CFrame.Angles(0, 0, math.rad(90)),
	Z = CFrame.Angles(0, math.rad(90), 0),
}

-- Returns the logical frame (CFrame at center) and size of anything placeable.
local function getFrame(obj)
	local t = typeof(obj)
	if t == "Instance" then
		if obj:IsA("BasePart") then
			local axis = obj:GetAttribute("Plumb_Axis")
			if axis and axis ~= "X" and CYL_ROT[axis] then
				local R = CYL_ROT[axis]
				local s = R:VectorToWorldSpace(obj.Size)
				return obj.CFrame * R:Inverse(), absV(s)
			end
			return obj.CFrame, obj.Size
		elseif obj:IsA("Model") then
			return obj:GetBoundingBox()
		elseif obj:IsA("Attachment") then
			return obj.WorldCFrame, Vector3.zero
		elseif obj:IsA("Folder") then
			local parts = {}
			for _, d in ipairs(obj:GetDescendants()) do
				if d:IsA("BasePart") then
					table.insert(parts, d)
				end
			end
			if #parts == 0 then
				fail("folder '" .. obj.Name .. "' has no parts")
			end
			local mn, mx = Vector3.one * math.huge, -Vector3.one * math.huge
			for _, p in ipairs(parts) do
				local h = p.Size * 0.5
				local e = absV(p.CFrame.XVector) * h.X + absV(p.CFrame.YVector) * h.Y + absV(p.CFrame.ZVector) * h.Z
				mn = mn:Min(p.Position - e)
				mx = mx:Max(p.Position + e)
			end
			return CFrame.new((mn + mx) / 2), mx - mn
		end
		fail("cannot get a frame for " .. obj:GetFullName() .. " (" .. obj.ClassName .. ")")
	elseif t == "CFrame" then
		return obj, Vector3.zero
	elseif t == "Vector3" or t == "table" then
		return CFrame.new(toV3(obj, "point")), Vector3.zero
	end
	fail("cannot get a frame for value of type " .. t)
end

Plumb.bounds = getFrame

local function worldAABB(cf, size)
	local h = size * 0.5
	local e = absV(cf.XVector) * h.X + absV(cf.YVector) * h.Y + absV(cf.ZVector) * h.Z
	return cf.Position - e, cf.Position + e
end

local ANCHOR_WORDS = {
	center = Vector3.zero, centre = Vector3.zero, middle = Vector3.zero, mid = Vector3.zero,
	top = Vector3.yAxis, up = Vector3.yAxis, bottom = -Vector3.yAxis, down = -Vector3.yAxis, base = -Vector3.yAxis,
	right = Vector3.xAxis, left = -Vector3.xAxis,
	front = -Vector3.zAxis, back = Vector3.zAxis, rear = Vector3.zAxis,
}

-- Anchor = point in normalized box coords (-1..1 per axis) + its primary face direction.
local function parseAnchor(a)
	if a == nil then
		return Vector3.zero, nil
	end
	local t = typeof(a)
	if t == "string" then
		local v = Vector3.zero
		local primary = nil
		for word in string.gmatch(string.lower(a), "%a+") do
			local d = ANCHOR_WORDS[word]
			if d == nil then
				fail(("unknown anchor word '%s' in \"%s\". Use top/bottom/left/right/front/back/center, "
					.. "combined with dots, e.g. \"top.front.left\""):format(word, a))
			end
			if primary == nil and d.Magnitude > 0 then
				primary = d
			end
			v += d
		end
		v = Vector3.new(math.clamp(v.X, -1, 1), math.clamp(v.Y, -1, 1), math.clamp(v.Z, -1, 1))
		return v, primary
	end
	local v = toV3(a, "anchor")
	local primary = nil
	local ax, ay, az = math.abs(v.X), math.abs(v.Y), math.abs(v.Z)
	if ax >= 0.999 and ax >= ay and ax >= az then
		primary = Vector3.new(math.sign(v.X), 0, 0)
	elseif ay >= 0.999 and ay >= az then
		primary = Vector3.new(0, math.sign(v.Y), 0)
	elseif az >= 0.999 then
		primary = Vector3.new(0, 0, math.sign(v.Z))
	end
	return v, primary
end

-- World position of an anchor on an object. inset moves the point inward
-- (toward the center) on every anchored axis except the primary face axis.
local function anchorPoint(obj, a, inset)
	local cf, size = getFrame(obj)
	local v, primary = parseAnchor(a)
	local p = v * size * 0.5
	if inset ~= nil and inset ~= 0 then
		local ins = toV3(inset, "inset")
		local function adj(pc, vc, ic, prim)
			if prim ~= 0 then
				return pc
			end
			return pc - math.sign(vc) * ic
		end
		local px, py, pz = 0, 0, 0
		if primary then
			px, py, pz = primary.X, primary.Y, primary.Z
		end
		p = Vector3.new(adj(p.X, v.X, ins.X, px), adj(p.Y, v.Y, ins.Y, py), adj(p.Z, v.Z, ins.Z, pz))
	end
	return cf:PointToWorldSpace(p), cf, primary
end

function Plumb.anchor(obj, a, inset)
	return (anchorPoint(obj, a, inset))
end

local function moveBy(obj, delta)
	if delta.Magnitude == 0 then
		return
	end
	if obj:IsA("BasePart") then
		obj.CFrame = cleanCF(obj.CFrame + delta)
	elseif obj:IsA("Model") then
		obj:PivotTo(cleanCF(obj:GetPivot() + delta))
	else
		for _, d in ipairs(obj:GetDescendants()) do
			if d:IsA("BasePart") then
				d.CFrame = cleanCF(d.CFrame + delta)
			end
		end
	end
end
Plumb.moveBy = moveBy

-- Set the logical frame of an object (cylinders keep their axis convention).
local function setFrame(obj, cf)
	if obj:IsA("BasePart") then
		local axis = obj:GetAttribute("Plumb_Axis")
		if axis and CYL_ROT[axis] then
			obj.CFrame = cleanCF(cf * CYL_ROT[axis])
		else
			obj.CFrame = cleanCF(cf)
		end
	elseif obj:IsA("Model") then
		obj:PivotTo(cleanCF(cf))
	else
		fail("cannot set frame of " .. obj.ClassName)
	end
end
Plumb.setFrame = setFrame

local function transformInstance(obj, T)
	if obj:IsA("BasePart") then
		obj.CFrame = cleanCF(T * obj.CFrame)
	elseif obj:IsA("Model") then
		obj:PivotTo(cleanCF(T * obj:GetPivot()))
	end
end

function Plumb.matchRotation(obj, target)
	local tcf = getFrame(target)
	if obj:IsA("Model") then
		obj:PivotTo(cleanCF(CFrame.new(obj:GetPivot().Position) * tcf.Rotation))
	else
		local cf = getFrame(obj)
		setFrame(obj, CFrame.new(cf.Position) * tcf.Rotation)
	end
	return obj
end

-- Rotate obj around a pivot point (world), axis "X"/"Y"/"Z" in world space or a Vector3.
function Plumb.rotateAround(obj, axis, degrees, pivot)
	local ax = typeof(axis) == "Vector3" and axis.Unit or Vector3[string.lower(axisName(axis)) .. "Axis"]
	local p = pivot and toV3(pivot, "pivot") or getFrame(obj).Position
	local T = CFrame.new(p) * CFrame.fromAxisAngle(ax, math.rad(degrees)) * CFrame.new(-p)
	transformInstance(obj, T)
	return obj
end

-- Core placement: move obj (translation only) so that its selfAnchor coincides
-- with target's targetAnchor. opts: offset (target-local), worldOffset, gap
-- (along the target face normal), inset / selfInset, matchRotation.
function Plumb.snap(obj, selfAnchor, target, targetAnchor, opts)
	opts = opts or {}
	if not isInstance(obj) then
		fail("snap: first argument must be a Part or Model")
	end
	if opts.matchRotation and target ~= nil then
		Plumb.matchRotation(obj, target)
	end
	local tp, tcf, primary = anchorPoint(target, targetAnchor or "center", opts.inset)
	if selfAnchor == nil then
		if primary then
			local v = parseAnchor(targetAnchor)
			-- opposite on the primary axis, same position on the others
			local pv = Vector3.new(
				primary.X ~= 0 and -primary.X or v.X,
				primary.Y ~= 0 and -primary.Y or v.Y,
				primary.Z ~= 0 and -primary.Z or v.Z
			)
			selfAnchor = pv
		else
			selfAnchor = Vector3.zero
		end
	end
	local sp = anchorPoint(obj, selfAnchor, opts.selfInset)
	local goal = tp
	if opts.offset then
		goal += tcf:VectorToWorldSpace(toV3(opts.offset, "offset"))
	end
	if opts.gap and opts.gap ~= 0 and primary then
		goal += tcf:VectorToWorldSpace(primary) * opts.gap
	end
	if opts.worldOffset then
		goal += toV3(opts.worldOffset, "worldOffset")
	end
	moveBy(obj, goal - sp)
	return obj
end
Plumb.place = Plumb.snap

local OPPOSITE = { right = "left", left = "right", top = "bottom", bottom = "top", front = "back", back = "front", up = "down", down = "up" }

local function withAlign(face, align)
	if align and align ~= "" and align ~= "center" then
		return face .. "." .. align
	end
	return face
end

function Plumb.stackOn(obj, target, opts)
	opts = opts or {}
	return Plumb.snap(obj, withAlign("bottom", opts.align), target, withAlign("top", opts.align), opts)
end

function Plumb.under(obj, target, opts)
	opts = opts or {}
	return Plumb.snap(obj, withAlign("top", opts.align), target, withAlign("bottom", opts.align), opts)
end

function Plumb.beside(obj, target, side, opts)
	opts = opts or {}
	side = string.lower(side or "right")
	local opp = OPPOSITE[side]
	if not opp then
		fail("beside: side must be right/left/front/back/top/bottom")
	end
	return Plumb.snap(obj, withAlign(opp, opts.align), target, withAlign(side, opts.align), opts)
end

function Plumb.centerOn(obj, target, opts)
	return Plumb.snap(obj, "center", target, "center", opts)
end

-- Drop an object straight down until it rests on whatever is below it.
function Plumb.dropToSurface(obj, opts)
	opts = opts or {}
	local cf, size = getFrame(obj)
	local mn, mx = worldAABB(cf, size)
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	local ignore = { obj }
	if opts.ignore then
		for _, v in ipairs(opts.ignore) do
			table.insert(ignore, v)
		end
	end
	params.FilterDescendantsInstances = ignore
	local best = nil
	-- cast from the center and the 4 bottom corners of the AABB, take the highest hit
	local samples = {
		Vector3.new((mn.X + mx.X) / 2, 0, (mn.Z + mx.Z) / 2),
		Vector3.new(mn.X + 0.01, 0, mn.Z + 0.01), Vector3.new(mx.X - 0.01, 0, mn.Z + 0.01),
		Vector3.new(mn.X + 0.01, 0, mx.Z - 0.01), Vector3.new(mx.X - 0.01, 0, mx.Z - 0.01),
	}
	local startY = mx.Y + (opts.fromAbove or 0)
	for _, s in ipairs(samples) do
		local r = Workspace:Raycast(Vector3.new(s.X, startY, s.Z), Vector3.new(0, -(opts.maxDistance or 1024), 0), params)
		if r and (best == nil or r.Position.Y > best) then
			best = r.Position.Y
		end
	end
	if best == nil then
		if Plumb.Config.GroundY then
			best = Plumb.Config.GroundY
		else
			return obj, false
		end
	end
	moveBy(obj, Vector3.new(0, best - mn.Y + (opts.gap or 0), 0))
	return obj, true
end

function Plumb.measure(a, anchorA, b, anchorB)
	local pa = anchorPoint(a, anchorA or "center")
	local pb = anchorPoint(b, anchorB or "center")
	return (pb - pa).Magnitude, pb - pa
end

---------------------------------------------------------------------------
-- Math helpers
---------------------------------------------------------------------------

local MathLib = {}
Plumb.Math = MathLib

function MathLib.lerp(a, b, t)
	return a + (b - a) * t
end

function MathLib.bezier(points, t)
	local pts = {}
	for i, p in ipairs(points) do
		pts[i] = toV3(p, "bezier point")
	end
	local n = #pts
	while n > 1 do
		for i = 1, n - 1 do
			pts[i] = pts[i]:Lerp(pts[i + 1], t)
		end
		n -= 1
	end
	return pts[1]
end

function MathLib.bezierPoints(points, count)
	local out = {}
	count = math.max(2, count or 12)
	for i = 0, count - 1 do
		table.insert(out, MathLib.bezier(points, i / (count - 1)))
	end
	return out
end

-- Centripetal-free uniform Catmull-Rom through all points.
function MathLib.catmullRom(points, samples, closed)
	samples = math.max(1, samples or 8)
	local pts = {}
	for i, p in ipairs(points) do
		pts[i] = toV3(p, "spline point")
	end
	local n = #pts
	if n < 3 then
		return pts
	end
	local function P(i)
		if closed then
			return pts[((i - 1) % n) + 1]
		end
		if i < 1 then
			return pts[1] * 2 - pts[2]
		elseif i > n then
			return pts[n] * 2 - pts[n - 1]
		end
		return pts[i]
	end
	local out = {}
	local segs = closed and n or n - 1
	for i = 1, segs do
		local p0, p1, p2, p3 = P(i - 1), P(i), P(i + 1), P(i + 2)
		for s = 0, samples - 1 do
			local t = s / samples
			local t2, t3 = t * t, t * t * t
			local v = ((p1 * 2) + (p2 - p0) * t + (p0 * 2 - p1 * 5 + p2 * 4 - p3) * t2 + (p1 * 3 - p0 - p2 * 3 + p3) * t3) * 0.5
			table.insert(out, v)
		end
	end
	table.insert(out, closed and pts[1] or pts[n])
	return out
end

-- Points on a circle/arc. axis = rotation axis ("Y" = horizontal circle).
function MathLib.arcPoints(center, radius, count, startDeg, endDeg, axis)
	center = toV3(center or Vector3.zero, "center")
	startDeg = startDeg or 0
	endDeg = endDeg or 360
	local full = math.abs(endDeg - startDeg) >= 360
	local n = count or 12
	local out = {}
	axis = axisName(axis, "Y")
	for i = 0, n - 1 do
		local t = full and i / n or (n == 1 and 0 or i / (n - 1))
		local a = math.rad(startDeg + (endDeg - startDeg) * t)
		local c, s = math.cos(a) * radius, math.sin(a) * radius
		local p
		if axis == "Y" then
			p = Vector3.new(c, 0, s)
		elseif axis == "X" then
			p = Vector3.new(0, s, c)
		else
			p = Vector3.new(c, s, 0)
		end
		table.insert(out, center + p)
	end
	return out
end

-- Resample a polyline so points are evenly spaced (spacing in studs).
function MathLib.resample(points, spacing)
	local pts = {}
	for i, p in ipairs(points) do
		pts[i] = toV3(p, "point")
	end
	if #pts < 2 then
		return pts
	end
	local out = { pts[1] }
	local carry = 0
	for i = 1, #pts - 1 do
		local a, b = pts[i], pts[i + 1]
		local len = (b - a).Magnitude
		local d = spacing - carry
		while d <= len do
			table.insert(out, a:Lerp(b, d / len))
			d += spacing
		end
		carry = len - (d - spacing)
	end
	if (out[#out] - pts[#pts]).Magnitude > spacing * 0.25 then
		table.insert(out, pts[#pts])
	end
	return out
end

---------------------------------------------------------------------------
-- Primitive creation
---------------------------------------------------------------------------

local PRIMITIVES = {
	Box = function()
		local p = Instance.new("Part")
		p.Shape = Enum.PartType.Block
		return p
	end,
	Cylinder = function()
		local p = Instance.new("Part")
		p.Shape = Enum.PartType.Cylinder
		return p
	end,
	Sphere = function()
		local p = Instance.new("Part")
		p.Shape = Enum.PartType.Ball
		return p
	end,
	Wedge = function()
		return Instance.new("WedgePart")
	end,
	CornerWedge = function()
		return Instance.new("CornerWedgePart")
	end,
}

local function newPart(kind, props)
	local maker = PRIMITIVES[kind]
	if not maker then
		fail("unknown primitive " .. tostring(kind))
	end
	local p = maker()
	applyProps(p, props)
	p:SetAttribute("Plumb_Shape", kind)
	return p
end

local function newModel(name)
	local m = Instance.new("Model")
	m.Name = name or "Model"
	return m
end

local function checkSize(v, what)
	if v.X <= 0 or v.Y <= 0 or v.Z <= 0 then
		fail(("%s must be positive on all axes, got %s"):format(what or "size", fmtV3(v)))
	end
	if v.X > 2048 or v.Y > 2048 or v.Z > 2048 then
		fail(("%s exceeds Roblox's 2048 stud limit: %s"):format(what or "size", fmtV3(v)))
	end
	return v
end

-- Build a primitive at logical frame cf (center). Returns the part.
local function createPrimitive(kind, item, cf, props)
	local p = newPart(kind, props)
	if kind == "Cylinder" then
		local axis = axisName(item.axis, "Y")
		local d, h
		if item.size ~= nil then
			local s = toV3(item.size, "size")
			local ai = AXIS_INDEX[axis]
			h = vecComp(s, ai)
			local others = {}
			for i = 1, 3 do
				if i ~= ai then
					table.insert(others, vecComp(s, i))
				end
			end
			d = math.min(others[1], others[2])
		else
			d = item.diameter or (item.radius and item.radius * 2)
			h = item.height or item.length
			if not d or not h then
				fail("Cylinder needs radius (or diameter) and height, or size")
			end
		end
		p.Size = cleanV3(checkSize(Vector3.new(h, d, d), "cylinder size"))
		p:SetAttribute("Plumb_Axis", axis)
		p.CFrame = cleanCF(cf * CYL_ROT[axis])
	elseif kind == "Sphere" then
		local d = item.diameter or (item.radius and item.radius * 2)
		if not d and item.size ~= nil then
			local s = toV3(item.size, "size")
			d = math.min(s.X, s.Y, s.Z)
		end
		if not d then
			fail("Sphere needs radius, diameter or size")
		end
		p.Size = cleanV3(checkSize(Vector3.new(d, d, d), "sphere size"))
		p.CFrame = cleanCF(cf)
	else
		if item.size == nil then
			fail(kind .. " needs size = {x, y, z}")
		end
		p.Size = cleanV3(checkSize(toV3(item.size, "size"), kind .. " size"))
		p.CFrame = cleanCF(cf)
	end
	return p
end

-- A straight member between two world points.
local function segmentFrame(a, b, up)
	local dir = b - a
	local len = dir.Magnitude
	if len < 1e-4 then
		fail("segment endpoints are identical")
	end
	up = up or Vector3.yAxis
	if math.abs(dir.Unit:Dot(up.Unit)) > 0.999 then
		up = math.abs(dir.Unit:Dot(Vector3.zAxis)) > 0.999 and Vector3.xAxis or Vector3.zAxis
	end
	return CFrame.lookAt((a + b) / 2, b, up), len
end

local function createSegment(a, b, item, props)
	local shape = item.shape and normKey(item.shape) or "box"
	local cf, len = segmentFrame(a, b, item.up and toV3(item.up, "up") or nil)
	len += 2 * (item.extend or 0)
	local w, h
	if item.section then
		local s = item.section
		w, h = s[1] or s.x or s.X, s[2] or s.y or s.Y
	else
		w = item.thickness or item.width or (item.radius and item.radius * 2) or item.diameter or 0.4
		h = item.height or w
	end
	if shape == "cylinder" or shape == "round" then
		local p = newPart("Cylinder", props)
		p.Size = cleanV3(checkSize(Vector3.new(len, w, w), "segment size"))
		p:SetAttribute("Plumb_Axis", "Z")
		p.CFrame = cleanCF(cf * CYL_ROT.Z)
		return p
	end
	local p = newPart("Box", props)
	p.Size = cleanV3(checkSize(Vector3.new(w, h, len), "segment size"))
	p.CFrame = cleanCF(cf)
	return p
end

---------------------------------------------------------------------------
-- Composite generators (each returns a Model whose pivot is the item frame)
---------------------------------------------------------------------------

local Generators = {}

local function addBox(model, name, cf, size, props)
	local p = newPart("Box", props)
	p.Name = name
	p.Size = cleanV3(checkSize(size, name .. " size"))
	p.CFrame = cleanCF(cf)
	p.Parent = model
	return p
end

-- Wall along local X, height Y, thickness Z, with rectangular openings.
-- openings = { {at = distance from wall start to opening center, width, height, bottom = 0, glass = bool}, ... }
function Generators.Wall(item, cf, props, ctx, origin)
	local L, H, T
	local extend = 0
	if item.from and item.to then
		local a = origin:PointToWorldSpace(toV3(item.from, "from"))
		local b = origin:PointToWorldSpace(toV3(item.to, "to"))
		local up = origin.UpVector
		local d = b - a
		local horiz = d - up * d:Dot(up)
		if horiz.Magnitude < 1e-4 then
			fail("Wall from/to must differ horizontally")
		end
		if math.abs(d:Dot(up)) > 1e-3 then
			table.insert(ctx.warnings, ("Wall '%s': from/to differ in height; using the 'from' height"):format(item.name or "Wall"))
		end
		H = item.height or fail("Wall needs height")
		T = item.thickness or 1
		L = horiz.Magnitude
		extend = item.extend
		if extend == nil then
			extend = T / 2 -- close corners when walls meet at their endpoints
		end
		local x = horiz.Unit
		local center = a + horiz / 2 + up * (H / 2)
		cf = CFrame.fromMatrix(center, x, up)
		if item.rot then
			cf = cf * rotCF(item.rot)
		end
	else
		local s = item.size and toV3(item.size, "size")
		L = item.length or (s and s.X) or fail("Wall needs length (or size, or from/to)")
		H = item.height or (s and s.Y) or fail("Wall needs height")
		T = item.thickness or (s and s.Z) or 1
		extend = item.extend or 0
	end
	local totalL = L + 2 * extend
	local model = newModel(item.name or "Wall")
	local ops = {}
	for i, o in ipairs(item.openings or {}) do
		local w = o.width or o[1]
		local h = o.height or o[2]
		local c = o.at or o.x
		local bottom = o.bottom or o.sill or 0
		if not (w and h and c) then
			fail(("Wall opening #%d needs at, width, height"):format(i))
		end
		local x0, x1 = c - w / 2 + extend, c + w / 2 + extend
		if x0 < -1e-6 or x1 > totalL + 1e-6 then
			fail(("Wall opening #%d (at=%s, width=%s) is outside the wall length %s"):format(i, fmtNum(c), fmtNum(w), fmtNum(L)))
		end
		if bottom < 0 or bottom + h > H + 1e-6 then
			fail(("Wall opening #%d (bottom=%s, height=%s) does not fit in wall height %s"):format(i, fmtNum(bottom), fmtNum(h), fmtNum(H)))
		end
		table.insert(ops, { x0 = x0, x1 = x1, y0 = bottom, y1 = bottom + h, glass = o.glass, name = o.name })
	end
	table.sort(ops, function(p, q)
		return p.x0 < q.x0
	end)
	for i = 2, #ops do
		if ops[i].x0 < ops[i - 1].x1 - 1e-6 then
			fail("Wall openings overlap each other")
		end
	end
	local function piece(name, x0, x1, y0, y1)
		if x1 - x0 > 1e-4 and y1 - y0 > 1e-4 then
			local size = Vector3.new(x1 - x0, y1 - y0, T)
			local c = Vector3.new((x0 + x1) / 2 - totalL / 2, (y0 + y1) / 2 - H / 2, 0)
			addBox(model, name, cf * CFrame.new(c), size, props)
		end
	end
	local cursor = 0
	for i, o in ipairs(ops) do
		piece("Pier" .. i, cursor, o.x0, 0, H)
		piece("Sill" .. i, o.x0, o.x1, 0, o.y0)
		piece("Lintel" .. i, o.x0, o.x1, o.y1, H)
		if o.glass then
			local gt = math.min(0.2, T / 2)
			local c = Vector3.new((o.x0 + o.x1) / 2 - totalL / 2, (o.y0 + o.y1) / 2 - H / 2, 0)
			local gp = newPart("Box", mergeProps(Plumb.Styles.glass, type(o.glass) == "table" and o.glass or nil))
			gp.Name = o.name or ("Glass" .. i)
			gp.Size = cleanV3(Vector3.new(o.x1 - o.x0, o.y1 - o.y0, gt))
			gp.CFrame = cleanCF(cf * CFrame.new(c))
			gp:SetAttribute("Plumb_Glass", true)
			gp.Parent = model
		end
		cursor = o.x1
	end
	piece("Pier" .. (#ops + 1), cursor, totalL, 0, H)
	model.WorldPivot = cleanCF(cf)
	return model
end

-- Roof. size = bounding box {x, y, z}. style = "gable" | "shed" | "flat".
-- ridge = "X" or "Z" (default: the longer horizontal side). overhang extends eaves.
function Generators.Roof(item, cf, props)
	local size = toV3(item.size, "size")
	local style = normKey(item.style or "gable")
	local ridge = axisName(item.ridge, size.X >= size.Z and "X" or "Z")
	local frame = cf
	local len, span = size.X, size.Z
	if ridge == "Z" then
		frame = cf * CFrame.Angles(0, math.rad(90), 0)
		len, span = size.Z, size.X
	end
	local o = item.overhang or 0
	len += 2 * o
	local H = size.Y
	local model = newModel(item.name or "Roof")
	if style == "gable" then
		local half = span / 2 + o
		local a = newPart("Wedge", props)
		a.Name = "SlopeA"
		a.Size = cleanV3(checkSize(Vector3.new(len, H, half), "roof slope"))
		a.CFrame = cleanCF(frame * CFrame.new(0, 0, -half / 2))
		a.Parent = model
		local b = newPart("Wedge", props)
		b.Name = "SlopeB"
		b.Size = a.Size
		b.CFrame = cleanCF(frame * CFrame.new(0, 0, half / 2) * CFrame.Angles(0, math.pi, 0))
		b.Parent = model
	elseif style == "shed" then
		local depth = span + 2 * o
		local w = newPart("Wedge", props)
		w.Name = "Slope"
		w.Size = cleanV3(checkSize(Vector3.new(len, H, depth), "roof slope"))
		local flip = item.high == "front"
		w.CFrame = cleanCF(frame * (flip and CFrame.Angles(0, math.pi, 0) or CFrame.identity))
		w.Parent = model
	elseif style == "flat" then
		addBox(model, "Slab", frame, Vector3.new(len, H, span + 2 * o), props)
	else
		fail("Roof style must be gable, shed or flat")
	end
	model.WorldPivot = cleanCF(cf)
	return model
end

-- Stairs. size = bounding box {width, rise, run}; ascends toward "front" (-Z) by default.
function Generators.Stairs(item, cf, props)
	local size = toV3(item.size, "size")
	local n = item.steps or math.max(2, math.round(size.Y / 1))
	local W, R, D = size.X, size.Y, size.Z
	local h, d = R / n, D / n
	local solid = item.solid ~= false
	local tread = item.tread or math.min(h, 0.4)
	local frame = cf
	if normKey(item.ascend or "front") == "back" then
		frame = cf * CFrame.Angles(0, math.pi, 0)
	end
	local model = newModel(item.name or "Stairs")
	for i = 1, n do
		local z1 = D / 2 - (i - 1) * d
		local z0 = z1 - d
		local yTop = -R / 2 + i * h
		local y0 = solid and -R / 2 or (yTop - tread)
		addBox(model, "Step" .. i, frame * CFrame.new(0, (y0 + yTop) / 2, (z0 + z1) / 2), Vector3.new(W, yTop - y0, d), props)
	end
	model.WorldPivot = cleanCF(cf)
	return model
end

-- Ring made of box segments. radius = centerline radius, thickness = radial size,
-- height = size along the axis, segments, arc (degrees), startAngle, axis.
local RING_FRAME = {
	Y = CFrame.identity,
	X = CFrame.Angles(0, 0, math.rad(90)),
	Z = CFrame.Angles(math.rad(-90), 0, 0),
}

local function ringParts(model, frame, r, t, h, n, arc, start, props, prefix)
	local step = arc / n
	local outer = r + t / 2
	local segLen = 2 * outer * math.tan(math.rad(step) / 2)
	for i = 1, n do
		local theta = math.rad(start + (i - 0.5) * step)
		local seg = frame * CFrame.Angles(0, -theta, 0) * CFrame.new(r, 0, 0)
		addBox(model, prefix .. i, seg, Vector3.new(t, h, segLen), props)
	end
end

function Generators.Ring(item, cf, props)
	local r = item.radius or fail("Ring needs radius (centerline)")
	local t = item.thickness or 0.5
	local h = item.height or 0.5
	local n = item.segments or 24
	local arc = item.arc or 360
	local axis = axisName(item.axis, "Y")
	local model = newModel(item.name or "Ring")
	ringParts(model, cf * RING_FRAME[axis], r, t, h, n, arc, item.startAngle or 0, props, "Seg")
	model.WorldPivot = cleanCF(cf)
	return model
end

-- Semicircular arch in the local XY plane, opening facing +-Z.
-- span = inner width, thickness = radial size, depth = size along Z.
-- "at" is the center of the bounding box (like every item).
function Generators.Arch(item, cf, props)
	local span = item.span or fail("Arch needs span (inner width)")
	local t = item.thickness or 1
	local depth = item.depth or 1
	local n = item.segments or 12
	local r = span / 2 + t / 2
	local R = r + t / 2
	local circleCenter = cf * CFrame.new(0, -R / 2, 0)
	local model = newModel(item.name or "Arch")
	ringParts(model, circleCenter * RING_FRAME.Z, r, t, depth, n, 180, 0, props, "Voussoir")
	model.WorldPivot = cleanCF(cf)
	return model
end

-- Cone approximated by stacked cylinders (good for pine trees, towers, spikes).
function Generators.Cone(item, cf, props)
	local radius = item.radius or (item.diameter and item.diameter / 2) or fail("Cone needs radius")
	local H = item.height or fail("Cone needs height")
	local n = item.layers or 6
	local topRadius = item.topRadius or 0
	local axis = axisName(item.axis, "Y")
	local frame = cf * (axis == "Y" and CFrame.identity or (axis == "X" and CFrame.Angles(0, 0, math.rad(-90)) or CFrame.Angles(math.rad(90), 0, 0)))
	local model = newModel(item.name or "Cone")
	local lh = H / n
	for i = 0, n - 1 do
		local t = i / n
		local rr = radius + (topRadius - radius) * t
		local p = newPart("Cylinder", props)
		p.Name = "Layer" .. (i + 1)
		p.Size = cleanV3(checkSize(Vector3.new(lh, rr * 2, rr * 2), "cone layer"))
		p:SetAttribute("Plumb_Axis", "Y")
		p.CFrame = cleanCF(frame * CFrame.new(0, -H / 2 + lh * (i + 0.5), 0) * CYL_ROT.Y)
		p.Parent = model
	end
	model.WorldPivot = cleanCF(cf)
	return model
end

-- Tube / rail / path along points (parent space). smooth = Catmull-Rom.
function Generators.Tube(item, cf, props, ctx, origin)
	local pts = item.points or fail("Tube needs points = {{x,y,z}, ...}")
	if #pts < 2 then
		fail("Tube needs at least 2 points")
	end
	local world = {}
	for i, p in ipairs(pts) do
		world[i] = origin:PointToWorldSpace(toV3(p, "point"))
	end
	if item.smooth ~= false and #world >= 3 then
		world = MathLib.catmullRom(world, item.samples or 6, item.closed)
	elseif item.closed then
		table.insert(world, world[1])
	end
	local shape = item.shape or "cylinder"
	local thick = item.thickness or (item.radius and item.radius * 2) or 0.5
	local model = newModel(item.name or "Tube")
	local joints = item.joints
	if joints == nil then
		joints = normKey(shape) == "cylinder"
	end
	local segItem = { shape = shape, thickness = thick, height = item.height, up = item.up, extend = item.extend }
	local count = 0
	for i = 1, #world - 1 do
		if (world[i + 1] - world[i]).Magnitude > 1e-3 then
			count += 1
			local s = createSegment(world[i], world[i + 1], segItem, props)
			s.Name = "Seg" .. count
			s.Parent = model
		end
	end
	if joints then
		local last = item.closed and #world - 1 or #world
		for i = 1, last do
			local j = newPart("Sphere", props)
			j.Name = "Joint" .. i
			j.Size = Vector3.new(thick, thick, thick)
			j.CFrame = cleanCF(CFrame.new(world[i]))
			j:SetAttribute("Plumb_Joint", true)
			j.Parent = model
		end
	end
	local pivotPos = world[1]
	model.WorldPivot = cleanCF(CFrame.new(pivotPos) * origin.Rotation)
	return model
end

Plumb.Generators = Generators

---------------------------------------------------------------------------
-- Mirroring
---------------------------------------------------------------------------

-- Reflect a CFrame (expressed in plane space) across axis a (1..3),
-- then re-orient using local symmetry axis k so the result is a valid rotation.
local function mirrorCF(cf, a, k)
	local c = { cf:GetComponents() }
	c[a] = -c[a]
	for j = 1, 3 do
		local idx = 3 + (a - 1) * 3 + j
		c[idx] = -c[idx]
	end
	for i = 1, 3 do
		local idx = 3 + (i - 1) * 3 + k
		c[idx] = -c[idx]
	end
	return CFrame.new(table.unpack(c))
end

local function symmetryAxis(part, localCF, a)
	if part:IsA("WedgePart") then
		return 1, true
	end
	local cols = { localCF.XVector, localCF.YVector, localCF.ZVector }
	local best, bestV = 1, -1
	for j = 1, 3 do
		local v = math.abs(vecComp(cols[j], a))
		if v > bestV then
			best, bestV = j, v
		end
	end
	local exact = not (part:IsA("CornerWedgePart") or part:IsA("UnionOperation") or part:IsA("MeshPart"))
	return best, exact
end

local function mirrorInstance(inst, a, plane, warnings)
	local parts = {}
	if inst:IsA("BasePart") then
		table.insert(parts, inst)
	end
	for _, d in ipairs(inst:GetDescendants()) do
		if d:IsA("BasePart") then
			table.insert(parts, d)
		end
	end
	local inexact = false
	for _, p in ipairs(parts) do
		local l = plane:ToObjectSpace(p.CFrame)
		local k, exact = symmetryAxis(p, l, a)
		if not exact then
			inexact = true
		end
		p.CFrame = cleanCF(plane * mirrorCF(l, a, k))
	end
	if inst:IsA("Model") then
		local l = plane:ToObjectSpace(inst.WorldPivot)
		local cols = { l.XVector, l.YVector, l.ZVector }
		local best, bestV = 1, -1
		for j = 1, 3 do
			local v = math.abs(vecComp(cols[j], a))
			if v > bestV then
				best, bestV = j, v
			end
		end
		inst.WorldPivot = cleanCF(plane * mirrorCF(l, a, best))
	end
	if inexact and warnings then
		table.insert(warnings, ("mirror of '%s' contains asymmetric parts (CornerWedge/Union/Mesh); result is rotated, not truly mirrored"):format(inst.Name))
	end
end

---------------------------------------------------------------------------
-- Declarative build
---------------------------------------------------------------------------

local KIND_ALIASES = {
	box = "Box", block = "Box", part = "Box", cube = "Box", cuboid = "Box",
	cylinder = "Cylinder", cyl = "Cylinder", disc = "Cylinder", disk = "Cylinder",
	sphere = "Sphere", ball = "Sphere",
	wedge = "Wedge", ramp = "Wedge",
	cornerwedge = "CornerWedge",
	segment = "Segment", beam = "Segment", rod = "Segment", line = "Segment",
	tube = "Tube", pipe = "Tube", path = "Tube", rail = "Tube",
	wall = "Wall",
	roof = "Roof",
	stairs = "Stairs", staircase = "Stairs", steps = "Stairs",
	ring = "Ring",
	arch = "Arch",
	cone = "Cone",
	group = "Group", model = "Group",
	copy = "Copy", clone = "Copy", instance = "Copy",
	subtract = "Subtract", cut = "Subtract",
}

local KIND_LIST = "Box, Cylinder, Sphere, Wedge, CornerWedge, Segment, Tube, Wall, Roof, Stairs, Ring, Arch, Cone, Group, Copy, Subtract"

local function itemKind(item)
	local k = item[1] or item.type or item.kind
	if type(k) ~= "string" then
		fail("each item needs its type as the first element, e.g. {\"Box\", name = \"Top\", size = {4, 1, 2}}. Types: " .. KIND_LIST)
	end
	local canon = KIND_ALIASES[normKey(k)]
	if not canon then
		fail(("unknown item type \"%s\". Types: %s"):format(k, KIND_LIST))
	end
	return canon
end

local function knownNames(ctx)
	local names = {}
	for k in pairs(ctx.registry) do
		table.insert(names, k)
	end
	table.sort(names)
	if #names > 40 then
		local cut = {}
		for i = 1, 40 do
			cut[i] = names[i]
		end
		table.insert(cut, "...")
		names = cut
	end
	return table.concat(names, ", ")
end

local function resolveRef(ctx, ref, origin)
	if ref == nil then
		fail("missing reference")
	end
	if isInstance(ref) then
		return ref
	end
	if type(ref) == "string" then
		local inst = ctx.registry[ref]
		if inst then
			return inst
		end
		-- allow "Group/Child" paths
		if string.find(ref, "/") then
			local cur = ctx.model
			for seg in string.gmatch(ref, "[^/]+") do
				cur = cur and cur:FindFirstChild(seg)
			end
			if cur then
				return cur
			end
		end
		fail(("reference \"%s\" not found (items can only reference items defined BEFORE them). Known names: %s"):format(ref, knownNames(ctx)))
	end
	-- point in parent space
	local t = typeof(ref)
	if t == "table" or t == "Vector3" then
		return origin:PointToWorldSpace(toV3(ref, "point"))
	elseif t == "CFrame" then
		return origin * ref
	end
	fail("invalid reference of type " .. t)
end

local function register(ctx, name, inst)
	if ctx.registry[name] ~= nil then
		local n = 2
		while ctx.registry[name .. "_" .. n] do
			n += 1
		end
		local newName = name .. "_" .. n
		table.insert(ctx.warnings, ("duplicate name '%s' renamed to '%s'"):format(name, newName))
		name = newName
		inst.Name = newName
	end
	ctx.registry[name] = inst
	table.insert(ctx.order, name)
	return name
end

local function resolveStyle(ctx, style)
	if style == nil then
		return nil
	end
	if type(style) == "table" then
		local merged = {}
		for _, s in ipairs(style) do
			merged = mergeProps(merged, resolveStyle(ctx, s))
		end
		return merged
	end
	local s = (ctx.styles and ctx.styles[style]) or Plumb.Styles[style] or Plumb.Styles[normKey(style)]
	if not s then
		local names = {}
		for k in pairs(Plumb.Styles) do
			table.insert(names, k)
		end
		if ctx.styles then
			for k in pairs(ctx.styles) do
				table.insert(names, k)
			end
		end
		table.sort(names)
		fail(("unknown style \"%s\". Available: %s"):format(tostring(style), table.concat(names, ", ")))
	end
	return s
end

local function snapOpts(s)
	return {
		offset = s.offset,
		worldOffset = s.worldOffset,
		gap = s.gap,
		inset = s.inset,
		selfInset = s.selfInset,
		matchRotation = s.matchRotation,
		align = s.align,
	}
end

local function refOf(spec)
	if type(spec) == "string" or isInstance(spec) then
		return spec, {}
	end
	if type(spec) == "table" then
		return spec.to or spec.target or spec.of, spec
	end
	fail("invalid placement spec")
end

local function applyPlacement(ctx, inst, item, origin)
	if item.snap then
		local s = item.snap
		local target = resolveRef(ctx, s.to or s.target, origin)
		Plumb.snap(inst, s.self, target, s.anchor or s.at or "center", snapOpts(s))
	end
	if item.on then
		local ref, s = refOf(item.on)
		Plumb.stackOn(inst, resolveRef(ctx, ref, origin), snapOpts(s))
	end
	if item.under then
		local ref, s = refOf(item.under)
		Plumb.under(inst, resolveRef(ctx, ref, origin), snapOpts(s))
	end
	if item.beside then
		local ref, s = refOf(item.beside)
		Plumb.beside(inst, resolveRef(ctx, ref, origin), s.side or "right", snapOpts(s))
	end
	if item.centerOn then
		local ref, s = refOf(item.centerOn)
		Plumb.centerOn(inst, resolveRef(ctx, ref, origin), snapOpts(s))
	end
	if item.drop then
		Plumb.dropToSurface(inst, type(item.drop) == "table" and item.drop or nil)
	end
	if item.nudge then
		moveBy(inst, origin:VectorToWorldSpace(toV3(item.nudge, "nudge")))
	end
end

local function cloneWithName(src, name, parent)
	local c = src:Clone()
	c.Name = name
	c.Parent = parent
	return c
end

local function applyPatterns(ctx, base, item, origin, parentInst)
	local list = { base }
	local baseName = base.Name
	local counter = 1
	local function nextName()
		counter += 1
		return baseName .. "_" .. counter
	end

	if item.array then
		local a = item.array
		local count = a.count or a[1] or fail("array needs count")
		local step
		if a.step then
			step = toV3(a.step, "array.step")
		else
			local spacing = a.spacing or fail("array needs step = {x,y,z} or spacing + axis")
			local ax = axisName(a.axis, "X")
			step = Vector3[string.lower(ax) .. "Axis"] * spacing
		end
		if a.centered then
			local shift = -step * (count - 1) / 2
			local T = origin * CFrame.new(shift) * origin:Inverse()
			transformInstance(base, T)
		end
		local current = table.clone(list)
		for _, src in ipairs(current) do
			for k = 1, count - 1 do
				local c = cloneWithName(src, nextName(), parentInst)
				transformInstance(c, origin * CFrame.new(step * k) * origin:Inverse())
				table.insert(list, c)
			end
		end
	end

	if item.grid then
		local g = item.grid
		local cx, cz = g.countX or g[1] or 1, g.countZ or g[2] or 1
		local sx, sz = g.stepX or g.spacingX or g.spacing or 1, g.stepZ or g.spacingZ or g.spacing or 1
		local current = table.clone(list)
		for _, src in ipairs(current) do
			for ix = 0, cx - 1 do
				for iz = 0, cz - 1 do
					if ix ~= 0 or iz ~= 0 then
						local c = cloneWithName(src, nextName(), parentInst)
						transformInstance(c, origin * CFrame.new(sx * ix, 0, sz * iz) * origin:Inverse())
						table.insert(list, c)
					end
				end
			end
		end
	end

	if item.radial then
		local r = item.radial
		local count = r.count or r[1] or fail("radial needs count")
		local total = r.angle or 360
		local stepDeg = (math.abs(total) >= 360) and total / count or total / math.max(1, count - 1)
		local center = toV3(r.center or Vector3.zero, "radial.center")
		local ax = axisName(r.axis, "Y")
		local axisVec = Vector3[string.lower(ax) .. "Axis"]
		local current = table.clone(list)
		for _, src in ipairs(current) do
			for k = 1, count - 1 do
				local c = cloneWithName(src, nextName(), parentInst)
				local R = CFrame.new(center) * CFrame.fromAxisAngle(axisVec, math.rad(stepDeg * k)) * CFrame.new(-center)
				transformInstance(c, origin * R * origin:Inverse())
				table.insert(list, c)
			end
		end
	end

	if item.mirror then
		local axes = string.upper(tostring(item.mirror))
		local planePoint = item.mirrorAt and toV3(item.mirrorAt, "mirrorAt") or Vector3.zero
		local plane = origin * CFrame.new(planePoint)
		for ax in string.gmatch(axes, "[XYZ]") do
			local a = AXIS_INDEX[ax]
			local current = table.clone(list)
			for _, src in ipairs(current) do
				local suffix = string.match(src.Name, "_m([XYZ]+)$")
				local root = suffix and string.sub(src.Name, 1, #src.Name - #suffix - 2) or src.Name
				local c = cloneWithName(src, root .. "_m" .. (suffix or "") .. ax, parentInst)
				mirrorInstance(c, a, plane, ctx.warnings)
				table.insert(list, c)
			end
		end
	end

	return list
end

local buildItems -- forward

local function buildItem(ctx, item, parentInst, origin, defaults)
	if type(item) ~= "table" then
		fail("each item must be a table")
	end
	local kind = itemKind(item)

	if kind == "Subtract" then
		local target = resolveRef(ctx, item.from or item.target, origin)
		if not target:IsA("BasePart") then
			fail("Subtract 'from' must be a single part")
		end
		local cutters = {}
		local cutterRefs = item.cutters or item.with or fail("Subtract needs cutters = {\"Name\", ...}")
		if type(cutterRefs) ~= "table" then
			cutterRefs = { cutterRefs }
		end
		for _, ref in ipairs(cutterRefs) do
			local c = resolveRef(ctx, ref, origin)
			if c:IsA("BasePart") then
				table.insert(cutters, c)
			else
				for _, d in ipairs(c:GetDescendants()) do
					if d:IsA("BasePart") then
						table.insert(cutters, d)
					end
				end
			end
		end
		local ok, union = pcall(function()
			return target:SubtractAsync(cutters)
		end)
		if not ok or not union then
			fail("SubtractAsync failed (CSG unavailable here, or invalid geometry): " .. tostring(union))
		end
		union.Name = target.Name
		union.Anchored = target.Anchored
		union.UsePartColor = true
		union.Color = target.Color
		union.Material = target.Material
		union.Parent = target.Parent
		for name, inst in pairs(ctx.registry) do
			if inst == target then
				ctx.registry[name] = union
			end
		end
		target:Destroy()
		if not item.keepCutters then
			for _, ref in ipairs(cutterRefs) do
				local c = resolveRef(ctx, ref, origin)
				for name, inst in pairs(ctx.registry) do
					if inst == c then
						ctx.registry[name] = nil
					end
				end
				c:Destroy()
			end
		end
		return
	end

	local name = item.name or kind
	local props = mergeProps(defaults, resolveStyle(ctx, item.style), item)
	if item.cutter then
		props = mergeProps(props, { color = "#FF3030", transparency = 0.6, canCollide = false, material = "SmoothPlastic" })
	end
	local at = toV3(item.at or item.pos or item.position, "at", Vector3.zero)
	local cf = origin * CFrame.new(at) * rotCF(item.rot or item.rotation)

	local inst
	if PRIMITIVES[kind] then
		inst = createPrimitive(kind, item, cf, props)
	elseif kind == "Segment" then
		local a = origin:PointToWorldSpace(toV3(item.from, "from"))
		local b = origin:PointToWorldSpace(toV3(item.to, "to"))
		inst = createSegment(a, b, item, props)
	elseif kind == "Group" then
		inst = newModel(name)
		inst.Parent = parentInst
		local groupDefaults = mergeProps(defaults, resolveStyle(ctx, item.style), item, item.defaults)
		buildItems(ctx, item.parts or item.children or item.items or {}, inst, cf, groupDefaults)
		inst.WorldPivot = cleanCF(cf)
	elseif kind == "Copy" then
		local src = resolveRef(ctx, item.of or item.source, origin)
		if not isInstance(src) then
			fail("Copy 'of' must name an existing item")
		end
		inst = src:Clone()
		inst.Parent = parentInst
		setFrame(inst, cf)
		applyPropsToAll(inst, mergeProps(resolveStyle(ctx, item.style), item))
	elseif Generators[kind] then
		inst = Generators[kind](item, cf, props, ctx, origin)
	else
		fail("unhandled kind " .. kind)
	end

	inst.Name = name
	if inst.Parent ~= parentInst then
		inst.Parent = parentInst
	end
	if item.cutter then
		inst:SetAttribute("Plumb_Cutter", true)
	end
	if item.validate == false then
		inst:SetAttribute("Plumb_NoValidate", true)
	end

	applyPlacement(ctx, inst, item, origin)
	local all = applyPatterns(ctx, inst, item, origin, parentInst)
	for _, i in ipairs(all) do
		register(ctx, i.Name, i)
	end
	return inst
end

buildItems = function(ctx, items, parentInst, origin, defaults)
	if type(items) ~= "table" then
		fail("'parts' must be a list of items")
	end
	for index, item in ipairs(items) do
		local ok, err = pcall(buildItem, ctx, item, parentInst, origin, defaults)
		if not ok then
			local label = type(item) == "table" and (item.name or item[1] or "?") or "?"
			local msg = tostring(err):gsub("^%[Plumb%] ", "")
			error(("[Plumb] item #%d (%s) in '%s': %s"):format(index, tostring(label), parentInst.Name, msg), 0)
		end
	end
end

local function beginRecording(name)
	local ok, CHS = pcall(function()
		return game:GetService("ChangeHistoryService")
	end)
	if not ok or not CHS then
		return nil
	end
	local ok2, id = pcall(function()
		return CHS:TryBeginRecording(name)
	end)
	if ok2 and id then
		return { chs = CHS, id = id }
	end
	return { chs = CHS }
end

local function endRecording(rec, success)
	if not rec then
		return
	end
	if rec.id then
		pcall(function()
			rec.chs:FinishRecording(rec.id, success and Enum.FinishRecordingOperation.Commit or Enum.FinishRecordingOperation.Cancel)
		end)
	else
		pcall(function()
			rec.chs:SetWaypoint("Plumb")
		end)
	end
end

--[[
	Plumb.build(spec) -> model, result
	spec = {
		name = "Table", parent = workspace, origin = {0,0,0} | CFrame, rot = {0,0,0},
		replace = true,          -- destroy an existing child with the same name first
		styles = { top = {material="Wood", color="#8B5A2B"} },
		defaults = { material = "SmoothPlastic", color = "gray" },
		validate = true,         -- run Plumb.validate after building and print the report
		validateOptions = {...},
		parts = { {"Box", name="Top", size={6,0.4,3}, at={0,3,0}}, ... },
	}
]]
function Plumb.build(spec)
	if type(spec) ~= "table" then
		fail("build(spec): spec must be a table")
	end
	local t0 = os.clock()
	local parent = spec.parent or Workspace
	local name = spec.name or "PlumbModel"
	local rec = beginRecording("Plumb: " .. name)
	if spec.replace ~= false then
		local existing = parent:FindFirstChild(name)
		if existing then
			existing:Destroy()
		end
	end
	local origin = toCF(spec.origin or spec.at) * rotCF(spec.rot)
	local model = newModel(name)
	model.Parent = parent
	local ctx = {
		model = model,
		registry = {},
		order = {},
		warnings = {},
		styles = spec.styles or {},
	}
	local ok, err = pcall(buildItems, ctx, spec.parts or spec.items or {}, model, origin, mergeProps(spec.defaults))
	if not ok then
		model:Destroy()
		endRecording(rec, false)
		error(err, 0)
	end
	model.WorldPivot = cleanCF(origin)
	local result = {
		model = model,
		parts = ctx.registry,
		names = ctx.order,
		warnings = ctx.warnings,
		ms = math.floor((os.clock() - t0) * 1000 + 0.5),
	}
	local count = 0
	for _, d in ipairs(model:GetDescendants()) do
		if d:IsA("BasePart") then
			count += 1
		end
	end
	result.partCount = count
	local lines = { ("Built \"%s\": %d parts in %d ms"):format(name, count, result.ms) }
	for _, w in ipairs(ctx.warnings) do
		table.insert(lines, "  [NOTE] " .. w)
	end
	if spec.validate ~= false then
		result.report = Plumb.validate(model, spec.validateOptions or {})
		table.insert(lines, result.report.text)
	end
	result.summary = table.concat(lines, "\n")
	if Plumb.Config.Verbose and not spec.silent then
		print(result.summary)
	end
	endRecording(rec, true)
	return model, result
end

-- Imperative single-item creation: Plumb.create("Box", {size=..., at=..., parent=...})
function Plumb.create(kind, item)
	item = table.clone(item or {})
	item[1] = kind
	local parent = item.parent or Workspace
	local ctx = { model = parent, registry = {}, order = {}, warnings = {}, styles = {} }
	local inst = buildItem(ctx, item, parent, toCF(item.origin), nil)
	for _, w in ipairs(ctx.warnings) do
		log("NOTE:", w)
	end
	return inst
end

for _, k in ipairs({ "Box", "Cylinder", "Sphere", "Wedge", "CornerWedge", "Segment", "Tube", "Wall", "Roof", "Stairs", "Ring", "Arch", "Cone" }) do
	Plumb[string.lower(k)] = function(item)
		return Plumb.create(k, item)
	end
end

function Plumb.clear(name, parent)
	local p = (parent or Workspace):FindFirstChild(name)
	if p then
		p:Destroy()
		return true
	end
	return false
end

---------------------------------------------------------------------------
-- Analysis: contacts, gaps, overlaps, z-fighting, floating
---------------------------------------------------------------------------

local function collectParts(root)
	local list = {}
	local function consider(p)
		if p:IsA("BasePart") and not p:GetAttribute("Plumb_NoValidate") then
			local anc = p
			local skip = false
			while anc and anc ~= root.Parent do
				if anc:GetAttribute("Plumb_NoValidate") then
					skip = true
					break
				end
				anc = anc.Parent
			end
			if not skip then
				table.insert(list, p)
			end
		end
	end
	if root:IsA("BasePart") then
		consider(root)
	end
	for _, d in ipairs(root:GetDescendants()) do
		consider(d)
	end
	return list
end

local function relName(root, inst)
	if inst == root then
		return inst.Name
	end
	local parts = {}
	local cur = inst
	while cur and cur ~= root do
		table.insert(parts, 1, cur.Name)
		cur = cur.Parent
	end
	return table.concat(parts, "/")
end

local function shapeOf(p)
	if p:IsA("Part") then
		if p.Shape == Enum.PartType.Block then
			return "box"
		elseif p.Shape == Enum.PartType.Ball then
			return "sphere"
		end
	end
	return "approx"
end

local function partData(p, root)
	local cf, size = p.CFrame, p.Size
	local mn, mx = worldAABB(cf, size)
	return {
		part = p,
		cf = cf,
		size = size,
		half = { size.X / 2, size.Y / 2, size.Z / 2 },
		axes = { cf.XVector, cf.YVector, cf.ZVector },
		shape = shapeOf(p),
		min = mn,
		max = mx,
		minDim = math.min(size.X, size.Y, size.Z),
		name = root and relName(root, p) or p.Name,
	}
end

local function satDepth(A, B)
	local d = B.cf.Position - A.cf.Position
	local minOverlap = math.huge
	local function test(L)
		local len = L.Magnitude
		if len < 1e-3 then
			return
		end
		L = L / len
		local ra = A.half[1] * math.abs(A.axes[1]:Dot(L)) + A.half[2] * math.abs(A.axes[2]:Dot(L)) + A.half[3] * math.abs(A.axes[3]:Dot(L))
		local rb = B.half[1] * math.abs(B.axes[1]:Dot(L)) + B.half[2] * math.abs(B.axes[2]:Dot(L)) + B.half[3] * math.abs(B.axes[3]:Dot(L))
		local o = ra + rb - math.abs(d:Dot(L))
		if o < minOverlap then
			minOverlap = o
		end
	end
	for i = 1, 3 do
		test(A.axes[i])
	end
	for i = 1, 3 do
		test(B.axes[i])
	end
	for i = 1, 3 do
		for j = 1, 3 do
			test(A.axes[i]:Cross(B.axes[j]))
		end
	end
	return minOverlap
end

local function sphereBoxDepth(S, B)
	local r = S.minDim / 2
	local l = B.cf:PointToObjectSpace(S.cf.Position)
	local hx, hy, hz = B.half[1], B.half[2], B.half[3]
	local cx = math.clamp(l.X, -hx, hx)
	local cy = math.clamp(l.Y, -hy, hy)
	local cz = math.clamp(l.Z, -hz, hz)
	local diff = l - Vector3.new(cx, cy, cz)
	local dist = diff.Magnitude
	if dist > 1e-9 then
		return r - dist
	end
	return r + math.min(hx - math.abs(l.X), hy - math.abs(l.Y), hz - math.abs(l.Z))
end

-- Signed depth: >0 penetration, <0 separation (lower bound), plus "approximate" flag.
local function pairDepth(A, B)
	if A.shape == "sphere" and B.shape == "sphere" then
		return A.minDim / 2 + B.minDim / 2 - (A.cf.Position - B.cf.Position).Magnitude, false
	elseif A.shape == "sphere" and B.shape == "box" then
		return sphereBoxDepth(A, B), false
	elseif A.shape == "box" and B.shape == "sphere" then
		return sphereBoxDepth(B, A), false
	end
	return satDepth(A, B), not (A.shape == "box" and B.shape == "box")
end

local FACE_NAMES = { { "Right", "Left" }, { "Top", "Bottom" }, { "Back", "Front" } }

local function coplanarFace(A, B)
	local map = {}
	for i = 1, 3 do
		local found = nil
		for j = 1, 3 do
			if math.abs(A.axes[i]:Dot(B.axes[j])) > 0.9999 then
				found = j
				break
			end
		end
		if not found then
			return nil
		end
		map[i] = found
	end
	local d = B.cf.Position - A.cf.Position
	for i = 1, 3 do
		local dist = d:Dot(A.axes[i])
		for si, s in ipairs({ 1, -1 }) do
			if math.abs(dist + s * B.half[map[i]] - s * A.half[i]) < 0.002 then
				local ok = true
				for k = 1, 3 do
					if k ~= i then
						local ov = A.half[k] + B.half[map[k]] - math.abs(d:Dot(A.axes[k]))
						if ov <= 0.002 then
							ok = false
						end
					end
				end
				if ok then
					return FACE_NAMES[i][si]
				end
			end
		end
	end
	return nil
end

local function containedIn(small, big)
	-- all 8 corners of small inside big (boxes)
	local h = small.half
	for sx = -1, 1, 2 do
		for sy = -1, 1, 2 do
			for sz = -1, 1, 2 do
				local w = small.cf:PointToWorldSpace(Vector3.new(sx * h[1], sy * h[2], sz * h[3]))
				local l = big.cf:PointToObjectSpace(w)
				if math.abs(l.X) > big.half[1] + 1e-3 or math.abs(l.Y) > big.half[2] + 1e-3 or math.abs(l.Z) > big.half[3] + 1e-3 then
					return false
				end
			end
		end
	end
	return true
end

local function analyze(root, opts)
	opts = opts or {}
	local cfg = Plumb.Config
	local tol = opts.tolerance or cfg.Tolerance
	local nearGap = opts.nearGap or cfg.NearGap
	local parts = collectParts(root)
	local data = {}
	for i, p in ipairs(parts) do
		data[i] = partData(p, root)
	end
	local n = #data
	local order = {}
	for i = 1, n do
		order[i] = i
	end
	table.sort(order, function(a, b)
		return data[a].min.X < data[b].min.X
	end)

	local parent = {}
	for i = 1, n do
		parent[i] = i
	end
	local function find(x)
		while parent[x] ~= x do
			parent[x] = parent[parent[x]]
			x = parent[x]
		end
		return x
	end
	local function union(a, b)
		local ra, rb = find(a), find(b)
		if ra ~= rb then
			parent[ra] = rb
		end
	end

	local contacts = {} -- [i] = { {j, depth}, ... }
	for i = 1, n do
		contacts[i] = {}
	end
	local gaps, overlaps, zfights, hidden = {}, {}, {}, {}

	for oi = 1, n do
		local i = order[oi]
		local A = data[i]
		for oj = oi + 1, n do
			local j = order[oj]
			local B = data[j]
			if B.min.X > A.max.X + nearGap then
				break
			end
			if B.min.Y <= A.max.Y + nearGap and B.max.Y >= A.min.Y - nearGap
				and B.min.Z <= A.max.Z + nearGap and B.max.Z >= A.min.Z - nearGap then
				local depth, approx = pairDepth(A, B)
				if depth >= -tol then
					union(i, j)
					table.insert(contacts[i], { j, depth })
					table.insert(contacts[j], { i, depth })
					if depth > 1e-4 and A.shape == "box" and B.shape == "box" then
						local face = coplanarFace(A, B)
						if face then
							local trA, trB = A.part.Transparency, B.part.Transparency
							if trA < 0.99 and trB < 0.99 then
								local same = A.part.Color == B.part.Color and A.part.Material == B.part.Material
								table.insert(zfights, { A = A, B = B, face = face, same = same })
							end
						end
						if depth > tol then
							local small, big = A, B
							if A.size.X * A.size.Y * A.size.Z > B.size.X * B.size.Y * B.size.Z then
								small, big = B, A
							end
							if containedIn(small, big) then
								table.insert(hidden, { small = small, big = big })
							end
						end
					end
					local thin = math.min(A.minDim, B.minDim)
					if depth > tol and depth > 0.05 and depth > (opts.deepOverlapRatio or cfg.DeepOverlapRatio) * thin then
						table.insert(overlaps, { A = A, B = B, depth = depth, approx = approx })
					end
				elseif depth > -nearGap and not approx then
					table.insert(gaps, { A = A, B = B, gap = -depth })
				end
			end
		end
	end

	-- components
	local comps = {}
	for i = 1, n do
		local r = find(i)
		comps[r] = comps[r] or {}
		table.insert(comps[r], i)
	end

	return {
		data = data,
		contacts = contacts,
		comps = comps,
		gaps = gaps,
		overlaps = overlaps,
		zfights = zfights,
		hidden = hidden,
		tol = tol,
	}
end

local function componentGrounded(root, A, comp, tol, groundY)
	local data = A.data
	if groundY then
		for _, i in ipairs(comp) do
			if data[i].min.Y <= groundY + tol then
				return true, "ground plane"
			end
		end
	end
	local oparams = OverlapParams.new()
	oparams.FilterType = Enum.RaycastFilterType.Exclude
	oparams.FilterDescendantsInstances = { root }
	local checked = 0
	for _, i in ipairs(comp) do
		checked += 1
		if checked > 300 then
			break
		end
		local D = data[i]
		local ok, hits = pcall(function()
			return Workspace:GetPartBoundsInBox(D.cf, D.size + Vector3.one * (tol * 2), oparams)
		end)
		if ok and hits then
			for _, h in ipairs(hits) do
				if not h:IsA("Terrain") then
					local E = partData(h, nil)
					local depth = pairDepth(D, E)
					if depth >= -tol then
						return true, h:GetFullName()
					end
				end
			end
		end
	end
	-- terrain / anything directly below the lowest part
	local lowest = comp[1]
	for _, i in ipairs(comp) do
		if data[i].min.Y < data[lowest].min.Y then
			lowest = i
		end
	end
	local L = data[lowest]
	local rparams = RaycastParams.new()
	rparams.FilterType = Enum.RaycastFilterType.Exclude
	rparams.FilterDescendantsInstances = { root }
	local c = (L.min + L.max) / 2
	local start = Vector3.new(c.X, L.min.Y + 0.05, c.Z)
	local ok, r = pcall(function()
		return Workspace:Raycast(start, Vector3.new(0, -(0.05 + tol * 3), 0), rparams)
	end)
	if ok and r then
		return true, r.Instance:GetFullName()
	end
	-- how far is it floating?
	local ok2, far = pcall(function()
		return Workspace:Raycast(start, Vector3.new(0, -2048, 0), rparams)
	end)
	if ok2 and far then
		return false, ("%s studs above %s"):format(fmtNum(L.min.Y - far.Position.Y), far.Instance.Name)
	elseif groundY then
		return false, ("%s studs above ground plane"):format(fmtNum(L.min.Y - groundY))
	end
	return false, "nothing below it"
end

--[[
	Plumb.validate(root, opts) -> report
	report.ok (no errors), report.issues = { {severity, code, message, parts}, ... }, report.text
	opts: tolerance, nearGap, groundY, checkFloating (true), deepOverlapRatio
]]
function Plumb.validate(root, opts)
	opts = opts or {}
	local cfg = Plumb.Config
	local A = analyze(root, opts)
	local data = A.data
	local issues = {}
	local function add(sev, code, msg, partsList)
		table.insert(issues, { severity = sev, code = code, message = msg, parts = partsList })
	end

	local n = #data
	-- bbox
	local mn, mx = Vector3.one * math.huge, -Vector3.one * math.huge
	for _, D in ipairs(data) do
		mn = mn:Min(D.min)
		mx = mx:Max(D.max)
	end
	local bbox = n > 0 and (mx - mn) or Vector3.zero

	-- floating
	if opts.checkFloating ~= false and n > 0 then
		local groundY = opts.groundY or cfg.GroundY
		local compList = {}
		for _, comp in pairs(A.comps) do
			table.insert(compList, comp)
		end
		table.sort(compList, function(a, b)
			return #a > #b
		end)
		local ungrounded = {}
		local anyGrounded = false
		for _, comp in ipairs(compList) do
			local grounded, info = componentGrounded(root, A, comp, A.tol, groundY)
			if grounded then
				anyGrounded = true
			else
				table.insert(ungrounded, { comp = comp, info = info })
			end
		end
		for _, u in ipairs(ungrounded) do
			local names = {}
			for k, i in ipairs(u.comp) do
				if k > 8 then
					table.insert(names, ("... (+%d more)"):format(#u.comp - 8))
					break
				end
				table.insert(names, data[i].name)
			end
			if #compList == 1 then
				add("WARN", "NOT_GROUNDED", ("the whole model is not resting on anything (%s). Use drop=true, Plumb.dropToSurface, or set groundY if it is intentionally floating"):format(u.info), names)
			else
				add(anyGrounded and "ERROR" or "WARN", "FLOATING",
					("%d part(s) are not connected to the rest of the model or the ground (%s): %s"):format(#u.comp, u.info, table.concat(names, ", ")), names)
			end
		end
	end

	for _, z in ipairs(A.zfights) do
		add(z.same and "INFO" or "ERROR", "Z_FIGHT",
			("%s and %s have coplanar overlapping faces (%s face of %s) -> flickering. Offset one by >= 0.01 or make it slightly smaller/larger")
				:format(z.A.name, z.B.name, z.face, z.A.name), { z.A.name, z.B.name })
	end
	for _, h in ipairs(A.hidden) do
		add("WARN", "HIDDEN", ("%s is completely inside %s (invisible, wasted part)"):format(h.small.name, h.big.name), { h.small.name, h.big.name })
	end
	for _, o in ipairs(A.overlaps) do
		add("INFO", "DEEP_OVERLAP", ("%s and %s interpenetrate by %s studs%s"):format(o.A.name, o.B.name, fmtNum(o.depth), o.approx and " (bounding-box estimate)" or ""), { o.A.name, o.B.name })
	end
	for _, g in ipairs(A.gaps) do
		add("WARN", "GAP", ("%s and %s are %s studs apart (almost touching - probably meant to touch)"):format(g.A.name, g.B.name, fmtNum(g.gap)), { g.A.name, g.B.name })
	end

	local unanchored, tiny = {}, {}
	for _, D in ipairs(data) do
		if not D.part.Anchored then
			table.insert(unanchored, D.name)
		end
		if D.minDim < 0.05 then
			table.insert(tiny, D.name)
		end
	end
	if #unanchored > 0 then
		add("WARN", "UNANCHORED", ("%d part(s) are not anchored and may fall: %s"):format(#unanchored, table.concat(unanchored, ", ", 1, math.min(8, #unanchored))), unanchored)
	end
	if #tiny > 0 then
		add("INFO", "TINY", ("%d part(s) thinner than 0.05 studs: %s"):format(#tiny, table.concat(tiny, ", ", 1, math.min(8, #tiny))), tiny)
	end
	if n > (opts.maxParts or cfg.MaxParts) then
		add("WARN", "PART_COUNT", ("%d parts (limit %d) - consider fewer, larger parts"):format(n, opts.maxParts or cfg.MaxParts), {})
	end

	-- format
	local rank = { ERROR = 1, WARN = 2, INFO = 3 }
	table.sort(issues, function(a, b)
		if rank[a.severity] ~= rank[b.severity] then
			return rank[a.severity] < rank[b.severity]
		end
		return a.code < b.code
	end)
	local counts = { ERROR = 0, WARN = 0, INFO = 0 }
	local perCode = {}
	local lines = { ("Validation of \"%s\": %d parts, size %s"):format(root.Name, n, fmtV3(bbox)) }
	for _, is in ipairs(issues) do
		counts[is.severity] += 1
		perCode[is.code] = (perCode[is.code] or 0) + 1
		local limit = opts.maxIssuesPerType or cfg.MaxIssuesPerType
		if perCode[is.code] <= limit then
			table.insert(lines, ("  [%s] %s: %s"):format(is.severity, is.code, is.message))
		elseif perCode[is.code] == limit + 1 then
			table.insert(lines, ("  [%s] %s: ... more issues of this type omitted"):format(is.severity, is.code))
		end
	end
	if #issues == 0 then
		table.insert(lines, "  OK - no issues found.")
	else
		table.insert(lines, ("  Summary: %d error(s), %d warning(s), %d info"):format(counts.ERROR, counts.WARN, counts.INFO))
	end
	return {
		ok = counts.ERROR == 0,
		errors = counts.ERROR,
		warnings = counts.WARN,
		infos = counts.INFO,
		issues = issues,
		partCount = n,
		size = bbox,
		text = table.concat(lines, "\n"),
	}
end

function Plumb.check(root, opts)
	local r = Plumb.validate(root, opts)
	print(r.text)
	return r
end

---------------------------------------------------------------------------
-- Describe: textual scene dump for the AI to read
---------------------------------------------------------------------------

local function shapeLabel(p)
	local s = p:GetAttribute("Plumb_Shape")
	if s then
		if s == "Cylinder" then
			return "Cylinder(" .. tostring(p:GetAttribute("Plumb_Axis") or "X") .. ")"
		end
		return s
	end
	if p:IsA("WedgePart") then
		return "Wedge"
	elseif p:IsA("CornerWedgePart") then
		return "CornerWedge"
	elseif p:IsA("Part") then
		if p.Shape == Enum.PartType.Ball then
			return "Sphere"
		elseif p.Shape == Enum.PartType.Cylinder then
			return "Cylinder(X)"
		end
		return "Box"
	elseif p:IsA("UnionOperation") then
		return "Union"
	elseif p:IsA("MeshPart") then
		return "Mesh"
	end
	return p.ClassName
end

--[[
	Plumb.describe(root, opts) -> string
	Positions/rotations are relative to the root's pivot (= build origin),
	sizes are logical (cylinders: {d, h, d} for axis Y).
	opts: maxParts (200), contacts (true)
]]
function Plumb.describe(root, opts)
	opts = opts or {}
	local pivot = root:IsA("Model") and root:GetPivot() or (root:IsA("BasePart") and root.CFrame or CFrame.identity)
	local A = analyze(root, opts)
	local data = A.data
	local mn, mx = Vector3.one * math.huge, -Vector3.one * math.huge
	for _, D in ipairs(data) do
		mn = mn:Min(D.min)
		mx = mx:Max(D.max)
	end
	local lines = {}
	table.insert(lines, ("%s \"%s\": %d parts. World bbox min %s max %s size %s. Pivot %s")
		:format(root.ClassName, root.Name, #data, fmtV3(mn), fmtV3(mx), fmtV3(mx - mn), fmtV3(pivot.Position)))
	table.insert(lines, "name | shape | size | at (pivot space) | rot (deg) | material color | contacts")
	local maxParts = opts.maxParts or 200
	for i, D in ipairs(data) do
		if i > maxParts then
			table.insert(lines, ("... %d more parts omitted"):format(#data - maxParts))
			break
		end
		local cf, size = getFrame(D.part)
		local rel = pivot:ToObjectSpace(cf)
		local rx, ry, rz = rel:ToOrientation()
		local contactNames = {}
		if opts.contacts ~= false then
			for k, c in ipairs(A.contacts[i]) do
				if k > 6 then
					table.insert(contactNames, "...")
					break
				end
				local other = data[c[1]]
				local rel2 = ""
				if math.abs(D.min.Y - other.max.Y) <= A.tol * 2 then
					rel2 = "on "
				elseif math.abs(D.max.Y - other.min.Y) <= A.tol * 2 then
					rel2 = "under "
				elseif c[2] > A.tol then
					rel2 = "in "
				end
				table.insert(contactNames, rel2 .. other.name)
			end
		end
		table.insert(lines, ("%s | %s | %s | %s | %s | %s #%s | %s"):format(
			D.name, shapeLabel(D.part), fmtV3(size), fmtV3(rel.Position),
			fmtV3(Vector3.new(math.deg(rx), math.deg(ry), math.deg(rz))),
			D.part.Material.Name, D.part.Color:ToHex(),
			#contactNames > 0 and table.concat(contactNames, ", ") or "-"
		))
	end
	local compCount = 0
	for _ in pairs(A.comps) do
		compCount += 1
	end
	table.insert(lines, ("Connected groups: %d. Gaps: %d, z-fights: %d, hidden: %d, deep overlaps: %d (run Plumb.validate for details)")
		:format(compCount, #A.gaps, #A.zfights, #A.hidden, #A.overlaps))
	local text = table.concat(lines, "\n")
	if opts.print ~= false and Plumb.Config.Verbose then
		print(text)
	end
	return text
end

---------------------------------------------------------------------------
-- Camera helper (so a screenshot tool can see the model)
---------------------------------------------------------------------------

local VIEW_DIRS = {
	iso = Vector3.new(1, 0.8, -1),
	front = Vector3.new(0, 0.15, -1),
	back = Vector3.new(0, 0.15, 1),
	left = Vector3.new(-1, 0.15, 0),
	right = Vector3.new(1, 0.15, 0),
	top = Vector3.new(0, 1, -0.01),
	bottom = Vector3.new(0, -1, -0.01),
}

function Plumb.view(target, angle, zoom)
	local cam = Workspace.CurrentCamera
	if not cam then
		fail("no CurrentCamera")
	end
	local cf, size = getFrame(target)
	local dir = VIEW_DIRS[string.lower(angle or "iso")]
	if not dir then
		fail("view angle must be iso, front, back, left, right, top or bottom")
	end
	local rot = typeof(target) == "Instance" and cf.Rotation or CFrame.identity
	dir = rot:VectorToWorldSpace(dir.Unit)
	local radius = math.max(size.Magnitude / 2, 1)
	local fov = math.rad(cam.FieldOfView)
	local dist = radius / math.sin(fov / 2) * (zoom or 1.05)
	local center = cf.Position
	cam.CFrame = CFrame.lookAt(center + dir * dist, center)
	cam.Focus = CFrame.new(center)
	return cam.CFrame
end

---------------------------------------------------------------------------
-- Misc tools
---------------------------------------------------------------------------

-- Weld all parts of a model to its PrimaryPart (or first part) and unanchor (for physics/vehicles).
function Plumb.weldAll(model, keepAnchoredRoot)
	local parts = collectParts(model)
	if #parts == 0 then
		return
	end
	local rootPart = model:IsA("Model") and model.PrimaryPart or parts[1]
	if not rootPart then
		rootPart = parts[1]
		model.PrimaryPart = rootPart
	end
	for _, p in ipairs(parts) do
		if p ~= rootPart then
			local w = Instance.new("WeldConstraint")
			w.Part0 = rootPart
			w.Part1 = p
			w.Parent = p
			p.Anchored = false
		end
	end
	rootPart.Anchored = keepAnchoredRoot == true
	return rootPart
end

function Plumb.scale(model, factor)
	if model:IsA("Model") then
		model:ScaleTo(model:GetScale() * factor)
	else
		fail("scale expects a Model")
	end
	return model
end

function Plumb.help()
	return [[
Plumb ]] .. Plumb.VERSION .. [[ - quick reference (+Y up, front = -Z, right = +X, degrees, studs)

BUILD (declarative, preferred):
  local model, res = Plumb.build{ name="Table", origin={0,0,0}, parent=workspace,
    styles={ top={material="Wood", color="#8B5A2B"} }, defaults={material="SmoothPlastic"},
    parts = {
      {"Box", name="Top", size={6,0.4,3}, at={0,3,0}, style="top"},
      {"Cylinder", name="Leg", radius=0.2, height=2.8,
        snap={to="Top", anchor="bottom.front.left", self="top", inset=0.4}, mirror="XZ"},
    }}
  print(res.summary)   -- build log + validation report

ITEM TYPES: Box(size) Cylinder(radius|diameter,height,axis) Sphere(radius) Wedge(size) CornerWedge(size)
  Segment(from,to,thickness,shape="Box"|"Cylinder") Tube(points,thickness,smooth,joints,closed)
  Wall(length|from/to,height,thickness,openings={{at,width,height,bottom,glass}})
  Roof(size,style="gable"|"shed"|"flat",ridge,overhang) Stairs(size={w,rise,run},steps,ascend,solid)
  Ring(radius,thickness,height,segments,arc,axis) Arch(span,thickness,depth) Cone(radius,height,layers)
  Group(parts=...) Copy(of="Name") Subtract(from="Name", cutters={"Hole"})  [mark cutters with cutter=true]

COMMON FIELDS: name, at (center, parent space), rot ({x,y,z} or yaw number), style, material, color,
  transparency, canCollide, tags, attributes, validate=false
PLACEMENT (applied after at/rot, translation only):
  snap={to=ref, anchor="top.front.left", self="bottom", inset=0.2, offset={x,y,z}, gap=0}
  on="Ref" | on={to="Ref", align="front.left", inset=.., offset=..}   under=..   beside={to=..., side="right", gap=0, align="bottom"}
  centerOn="Ref"   drop=true (raycast down onto surface)   nudge={x,y,z}
  ref = earlier item name, "Group/Child", an Instance, or a point {x,y,z} in parent space
ANCHORS: center | top bottom left right front back, combined with dots: "bottom.front.left"
PATTERNS: array={count=5, step={2,0,0}} or {count, spacing, axis, centered}
  grid={countX, countZ, stepX, stepZ}   radial={count=8, axis="Y", center={0,0,0}, angle=360}
  mirror="X" | "XZ" (mirrorAt={x,y,z}); copies are named Name_2.. and Name_mX, Name_mZ, Name_mXZ

IMPERATIVE: Plumb.box{...} Plumb.cylinder{...} ... Plumb.create(type, item)
  Plumb.snap(obj, selfAnchor, target, targetAnchor, opts)  Plumb.stackOn(obj, target, {align})  Plumb.under
  Plumb.beside(obj, target, side, {gap, align})  Plumb.centerOn  Plumb.dropToSurface(obj)  Plumb.rotateAround(obj, "Y", 90, point)
  Plumb.anchor(obj, "top.left") -> Vector3   Plumb.bounds(obj) -> cf, size   Plumb.measure(a, "top", b, "bottom")
VERIFY: Plumb.validate(model) -> report (.ok .issues .text)  Plumb.check(model) prints it
  Plumb.describe(model) -> text table of every part (size, at, rot, material, contacts)
  Plumb.view(model, "iso"|"front"|"top"|...) positions the Studio camera for screenshots
MATH: Plumb.Math.catmullRom(points, samples, closed) bezierPoints(points, n) arcPoints(center, r, n, a0, a1, axis) resample(points, spacing)
OTHER: Plumb.clear(name) Plumb.weldAll(model) Plumb.scale(model, f) Plumb.Styles Plumb.Palette Plumb.Config
]]
end

return Plumb
