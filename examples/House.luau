-- Plumb example: a small house with door, windows, gable roof, porch stairs, fence and a tree.
-- Paste into the Studio Command Bar (Plumb must be in ReplicatedStorage).
local Plumb = require(game.ReplicatedStorage.Plumb)

local W, D, H, T = 20, 14, 10, 1 -- house width (X), depth (Z), wall height, wall thickness

local model, res = Plumb.build{
	name = "DemoHouse",
	origin = {0, 0, 0},
	styles = {
		walls = { material = "Plaster", color = "#E6DCC8" },
		trim = { material = "Wood", color = "#5C4033" },
	},
	parts = {
		{"Box", name = "Floor", size = {W + 2, 1, D + 2}, at = {0, 0.5, 0}, style = "concrete"},

		{"Group", name = "Walls", style = "walls", parts = {
			{"Wall", name = "FrontWall", from = {-W/2, 1, -D/2}, to = {W/2, 1, -D/2}, height = H, thickness = T,
				openings = {
					{at = W/2, width = 4, height = 7, bottom = 0},             -- door
					{at = 4, width = 3, height = 3, bottom = 3, glass = true},  -- window
					{at = W - 4, width = 3, height = 3, bottom = 3, glass = true},
				}},
			{"Wall", name = "BackWall", from = {-W/2, 1, D/2}, to = {W/2, 1, D/2}, height = H, thickness = T,
				openings = {{at = W/2, width = 5, height = 3, bottom = 3, glass = true}}},
			-- side walls fit exactly between the front and back walls
			{"Wall", name = "LeftWall", from = {-W/2, 1, -D/2 + T/2}, to = {-W/2, 1, D/2 - T/2}, height = H, thickness = T, extend = 0,
				openings = {{at = (D - T)/2, width = 3, height = 3, bottom = 3, glass = true}}},
			{"Wall", name = "RightWall", from = {W/2, 1, -D/2 + T/2}, to = {W/2, 1, D/2 - T/2}, height = H, thickness = T, extend = 0},
		}},

		{"Roof", name = "Roof", size = {W + 1, 5, D + 1}, style = "roof", overhang = 1, on = "Walls"},

		-- top step touches the floor, stairs go down toward the front
		{"Stairs", name = "Porch", size = {6, 1, 3}, steps = 2, ascend = "back", style = "concrete",
			beside = {to = "Floor", side = "front", align = "top"}},

		{"Box", name = "Post", size = {0.4, 3, 0.4}, style = "trim", at = {-14, 1.5, 12},
			array = {count = 8, spacing = 4, axis = "X"}},
		{"Segment", name = "Rail", from = {-14, 2.6, 12}, to = {14, 2.6, 12}, thickness = 0.3, style = "trim"},

		{"Group", name = "Tree", at = {16, 0, 10}, parts = {
			{"Cylinder", name = "Trunk", radius = 0.6, height = 5, at = {0, 2.5, 0}, style = "darkwood"},
			{"Cone", name = "Crown", radius = 3, height = 7, layers = 5, style = "leaves", on = "Trunk"},
		}},
	},
}

Plumb.view(model, "iso")
print(Plumb.describe(model, { maxParts = 40 }))
