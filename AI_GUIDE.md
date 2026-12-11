# Plumb — Guide for AI models building in Roblox Studio

> **For the human:** give this file to your AI (paste it into the chat, add it to a project, or put it in the system prompt).
> The AI must be able to run Luau in Studio (for example through the Roblox Studio MCP `run_code` tool, or you paste its code into the Command Bar).

You build 3D models in Roblox Studio with the **Plumb** library. Do **not** compute CFrames by hand.
Describe the model as data, place parts by **relationships**, then **read the validation report and fix every ERROR/WARN** before you finish.

```lua
local Plumb = require(game.ReplicatedStorage.Plumb)
```

## 1. Coordinate rules (memorize)

| Rule | Value |
|---|---|
| Up | +Y |
| Front | −Z (the LookVector). Back = +Z |
| Right | +X. Left = −X |
| Units | studs (a character is ~5 studs tall; a door ~4×7; a story ~10–12) |
| Rotation | `rot = {x, y, z}` in degrees, same as Part.Orientation. `rot = 90` means yaw 90° around Y |
| `at` | always the **center of the item's bounding box**, in the parent's space |
| Cylinder | `radius`, `height`, `axis = "Y"` (standing, default), `"X"` or `"Z"` (lying) |

## 2. The workflow (always follow it)

1. **Plan** in real-world proportions. Write the dimensions down first.
2. **Build** with one `Plumb.build{...}` call. Use relationships (`on`, `snap`, `beside`, `mirror`, `array`) instead of hand-computed `at` whenever a part touches another part.
3. **Read** `res.summary` (it is also printed). It contains the validation report.
4. **Fix** every `[ERROR]` and `[WARN]` by editing the spec and calling `Plumb.build` again with the same `name` (it replaces the old model, and it is undoable).
5. **Inspect** with `print(Plumb.describe(model))` when you need to know exact sizes/positions. If you have a screenshot tool, call `Plumb.view(model, "iso")` first.

## 3. Minimal example — a table with 4 legs

```lua
local Plumb = require(game.ReplicatedStorage.Plumb)
local model, res = Plumb.build{
  name = "Table",
  origin = {0, 0, 0},
  parts = {
    {"Box", name = "Top", size = {6, 0.4, 3}, at = {0, 3.0, 0}, style = "wood"},
    -- leg's top-front-left corner flush under the table's bottom-front-left corner, 0.3 inset,
    -- then mirrored to the other 3 corners
    {"Box", name = "Leg", size = {0.4, 2.8, 0.4}, style = "darkwood",
      snap = {to = "Top", anchor = "bottom.front.left", inset = 0.3}, mirror = "XZ"},
  },
}
print(res.summary)
```

Mirror planes pass through the build origin (or `mirrorAt`), so build symmetric models centered on the origin in X/Z.

## 4. Item types

| Type | Key fields |
|---|---|
| `Box` | `size = {x,y,z}` |
| `Cylinder` | `radius`/`diameter`, `height`, `axis` |
| `Sphere` | `radius`/`diameter` |
| `Wedge` | `size`. The slope faces front (−Z) and up; the tall vertical face is at the back (+Z) |
| `CornerWedge` | `size` |
| `Segment` | `from`, `to` (points), `thickness`, `shape = "Box"`/`"Cylinder"`, `extend` — beams, rails, poles between two points |
| `Tube` | `points = {...}`, `thickness`, `smooth = true` (Catmull-Rom), `joints`, `closed`, `shape` — pipes, curved railings, cables |
| `Wall` | `length`, `height`, `thickness` **or** `from`/`to` (base line) + `height`, `thickness`; `openings = {{at=, width=, height=, bottom=, glass=true}}` where `at` = distance from the wall start to the opening center. Walls from `from`/`to` extend by thickness/2 at both ends so corners close |
| `Roof` | `size = {x,y,z}` (bounding box), `style = "gable"/"shed"/"flat"`, `ridge = "X"/"Z"`, `overhang` |
| `Stairs` | `size = {width, rise, run}`, `steps`, `ascend = "front"/"back"`, `solid` |
| `Ring` | `radius` (centerline), `thickness`, `height`, `segments`, `arc`, `axis` — wheels, round towers, rims |
| `Arch` | `span` (inner width), `thickness`, `depth`, `segments` |
| `Cone` | `radius`, `height`, `layers`, `topRadius` — pine trees, spires |
| `Group` | `parts = {...}`, `defaults` — child coordinates are relative to the group's `at`/`rot` |
| `Copy` | `of = "Name"` + `at`/`rot` — duplicates an earlier item |
| `Subtract` | `from = "Name"`, `cutters = {"Hole"}` — CSG. Mark the cutter items with `cutter = true` |

Common fields: `name`, `at`, `rot`, `style`, `material`, `color`, `transparency`, `canCollide`, `tags`, `attributes`, `validate = false`.

Colors: `"#RRGGBB"`, `{r,g,b}` 0–255, BrickColor names, or palette names (`wood`, `darkwood`, `brick`, `stone`, `glass`, `leaf`, `roof`, `metal`, ...).
Built-in styles: `wood, darkwood, lightwood, brick, concrete, stone, cobblestone, plaster, glass, metal, steel, roof, tiles, grass, leaves, sand, water, fabric, neon, plastic`. Define your own in `styles = {...}`.

### New in 1.1

| Type | Key fields |
|---|---|
| `Light` | `type = "PointLight"/"SpotLight"/"SurfaceLight"`, `brightness`, `range`, `color`, `angle`, `shadows`, `at` — an invisible holder part that carries the light |
| `Effect` | `type = "Fire"/"Smoke"/"Sparkles"/"ParticleEmitter"`, `size`, `heat`, `color`, `rate`, `lifetime`, `at` |
| `Tree` | `height`, `levels` (1-5), `branches` (2-4), `spread`, `seed`, `trunk` (style), `leaves` (style), `leafColor`, `leafSize`. **`at` is the base of the trunk**; use `on = "Ground"` |
| `Mesh` | `asset = <mesh id>`, `size` / `scale` / `height`, `textureId`, `collision`. Needs a public or owned mesh |
| `Asset` | `id = <toolbox model id>`, `height` / `scale`. Scripts inside are removed unless `keepScripts = true` |
| `Terrain` | `shape = "block"/"ball"/"cylinder"/"wedge"/"hills"`, `material`, `size`, `at`, `erase = true`. Hills: `size = {w, maxHeight, d}`, `seed`, `resolution`, `island` |
| `Hinge` | `fixed`, `moves`, `anchor` or `at`, `axis`, `limits = {lo, hi}` (degrees), `motor = {speed}` or `servo = {target, speed}` — doors |
| `Slider` | `fixed`, `moves`, `axis`, `limits = {lo, hi}` (studs), `servo = {target, speed}` — lifts, drawers |
| `Spring` / `Rope` | `fixed`, `moves`, `anchorA`, `anchorB`, `length`, `stiffness`, `damping`, `visible` |
| `Weld` | `fixed`, `moves`, `unanchor` |

Lights and effects can also be attached to a part: `{"Box", name="Lamp", ..., light = {type="PointLight", range=16}, effects = {"Fire"}}`.
Constraint items make the `moves` item unanchored (a group is welded together); the `fixed` item stays anchored.
`Subtract` accepts `collision = "Hull"/"Box"/"Default"` and `render = "Performance"`, and if CSG fails it leaves the part uncut and reports a note (`strict = true` makes it an error).
Prefer `Wall` openings over `Subtract`: they need no CSG.
PBR: `Plumb.registerMaterialVariant(name, baseMaterial, {color=, normal=, metalness=, roughness=})`, then use `material = base, materialVariant = name`. For MeshParts: `surface = {color=, normal=, metalness=, roughness=}`.

### Editing an existing model

```lua
print(Plumb.export(workspace.House))   -- text of a Plumb.build call that recreates it (flat, exact)
local spec = Plumb.exportSpec(workspace.House)   -- or as a table to edit and rebuild
```
Unions are approximated by boxes, lights/constraints are not exported. Read the text, change what is needed, rebuild with `Plumb.build`.

### Self test

Run `Plumb.selfTest()` once after installing. It prints PASS/FAIL for each check (placement, mirror, wall openings, validation, export round trip, hinge, lights, tree). Report any FAIL line to the human.

## 5. Placement by relationship (use these instead of computing `at`)

Placement moves the item (translation only) **after** `at`/`rot`. References are names of **earlier** items, `"Group/Child"` paths, Instances, or points `{x,y,z}`.

| Field | Meaning |
|---|---|
| `on = "Base"` | stand on top of Base, centered |
| `on = {to="Base", align="front.left", inset=0.2}` | stand on Base, flush with its front-left corner, 0.2 inward |
| `under = "Top"` | hang below |
| `beside = {to="WallA", side="right", gap=0, align="bottom"}` | put next to it, bottoms aligned |
| `snap = {to="Top", anchor="bottom.front.left", self="top", inset=0.3, offset={0,0,0}, gap=0}` | general form: move my `self` anchor onto the target's `anchor` |
| `centerOn = "X"` | centers coincide |
| `drop = true` | raycast down and rest on whatever is below |
| `nudge = {x,y,z}` | small final translation |

Anchors: `center`, `top`, `bottom`, `left`, `right`, `front`, `back`, combined with dots: `"top.back.right"`.
If `self` is omitted it defaults to the opposite face with the same corner (flush placement).
`inset` moves the target point inward on the non-face axes. `offset` is in the target's local axes. `gap` pushes away along the face normal.

## 6. Patterns

```lua
array  = {count = 6, step = {2, 0, 0}}            -- or {count=6, spacing=2, axis="X", centered=true}
grid   = {countX = 4, countZ = 3, stepX = 5, stepZ = 5}
radial = {count = 8, axis = "Y", center = {0,0,0}, angle = 360}
mirror = "X"   -- or "Z", "XZ"; plane through origin or mirrorAt = {x,y,z}
```

Copies are named `Name_2`, `Name_3`, ... and `Name_mX`, `Name_mZ`, `Name_mXZ`.

## 7. Reading the report

| Code | Meaning | Typical fix |
|---|---|---|
| `FLOATING` (ERROR) | parts not connected to the rest or the ground | use `on`/`snap`, fix heights |
| `NOT_GROUNDED` (WARN) | whole model in the air | `drop = true` on the root items, or put origin on the ground |
| `Z_FIGHT` (ERROR) | two faces in the same plane overlap → flicker | offset one part by ≥ 0.01, or make it slightly bigger/smaller |
| `GAP` (WARN) | parts 0.01–0.1 apart, almost touching | use relationships instead of numbers |
| `HIDDEN` (WARN) | part completely inside another | delete it |
| `DEEP_OVERLAP` (INFO) | strong interpenetration | usually fine for joints; check intent |
| `UNANCHORED`, `TINY`, `PART_COUNT` | as named | |

Do not declare the task finished while `res.report.errors > 0`.

## 8. Imperative API (for small edits to existing models)

```lua
local lamp = Plumb.cylinder{radius = 0.3, height = 4, parent = workspace.Room}
Plumb.stackOn(lamp, workspace.Room.Desk, {align = "back.right", inset = 0.5})
Plumb.beside(obj, target, "left", {gap = 0.5, align = "bottom"})
Plumb.snap(obj, "bottom", target, "top.front", {inset = 1})
Plumb.rotateAround(obj, "Y", 45)        -- around its own center
Plumb.dropToSurface(obj)
print(Plumb.anchor(target, "top.front.left"), Plumb.measure(a, "top", b, "bottom"))
Plumb.check(workspace.Room)             -- validation report
print(Plumb.describe(workspace.Room))   -- part table
print(Plumb.help())                     -- full API reference
```

## 9. Quality tips

- Real proportions: door 4×7, window 3×3 at sill 3, table height 3, chair seat 1.8, story 10–12, wall thickness 0.5–1.
- Prefer fewer, larger parts. Use `Wall` openings instead of many small boxes.
- Give every item a meaningful `name`; reports and `describe` use them.
- Keep a consistent material palette via `styles`.
- Build big models as several `Group`s (e.g. `Walls`, `Roof`, `Furniture`) so you can rebuild and inspect each part.
