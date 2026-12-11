# Plumb

**Precise, AI-first construction for Roblox Studio.**
Describe models as data, snap parts by relationships, and get validation reports that let AI fix its own builds.

**مكتبة نمذجة دقيقة لـ Roblox Studio مصمَّمة للذكاء الاصطناعي.**
تصف النموذج كبيانات، وتضع الأجزاء بالعلاقات بدل الإحداثيات، وتعطي تقارير فحص تساعد الذكاء الاصطناعي على تصحيح أخطائه بنفسه.

---

## Why Plumb?

AI models are bad at two things when building in Roblox: computing CFrames and rotations by hand, and seeing what they built.
Plumb removes both problems:

- **Declarative builds**: one `Plumb.build{...}` call describes a whole model.
- **Relationships, not coordinates**: `on`, `snap`, `beside`, `under`, with anchors like `"bottom.front.left"` and `inset`.
- **Patterns**: `array`, `grid`, `radial`, and mathematically correct `mirror`.
- **Composite generators**: walls with door/window openings and glass, gable/shed/flat roofs, stairs, rings, arches, cones, smooth tubes, beams between two points, CSG subtraction.
- **Validation reports**: floating parts, near-miss gaps, z-fighting, hidden parts, deep overlaps, unanchored parts.
- **Scene description**: `Plumb.describe(model)` prints a text table of every part (size, position, rotation, material, contacts).
- **Camera helper**: `Plumb.view(model, "iso")` for screenshot-capable AI tools.
- **Lights and effects**: `PointLight`, `SpotLight`, `SurfaceLight`, `Fire`, `Smoke`, `Sparkles`, `ParticleEmitter` as items or attached to parts.
- **Interactive parts**: `Hinge`, `Slider`, `Spring`, `Rope`, `Weld` so doors and lifts work without extra scripting.
- **Organic and terrain**: branching `Tree`, Smooth Terrain blocks/balls/cylinders and noise `hills`.
- **Assets**: `Mesh` (by mesh id) and `Asset` (Toolbox models, scripts stripped by default), PBR via MaterialVariants.
- **Reverse engineering**: `Plumb.export(model)` turns an existing model into Plumb code so an AI can edit it.
- **Self test**: `Plumb.selfTest()` checks the library inside Studio.
- **Undoable**: each build is one Ctrl+Z step; rebuilding with the same name replaces the old model.

## Install

1. Download `Plumb.rbxmx` from the [latest Release](../../releases/latest) and drag it into Roblox Studio.
2. Move the `Plumb` ModuleScript into **ReplicatedStorage**.

Or copy `src/Plumb.luau` into a new ModuleScript named `Plumb`.

## Quick start

```lua
local Plumb = require(game.ReplicatedStorage.Plumb)

local model, res = Plumb.build{
  name = "Table",
  parts = {
    {"Box", name = "Top", size = {6, 0.4, 3}, at = {0, 3, 0}, style = "wood"},
    {"Box", name = "Leg", size = {0.4, 2.8, 0.4}, style = "darkwood",
      snap = {to = "Top", anchor = "bottom.front.left", inset = 0.3}, mirror = "XZ"},
  },
}
print(res.summary) -- build log + validation report
```

See [`examples/House.luau`](examples/House.luau) for a full house with doors, windows, roof, stairs, fence and a tree.

## Using it with AI

Give [`AI_GUIDE.md`](AI_GUIDE.md) to your AI assistant (in the chat, a project, or its system prompt).
It works best when the AI can run Luau inside Studio, for example through the Roblox Studio MCP server, so it can build, read the report and correct itself in a loop.

## Conventions

+Y is up, front is −Z, right is +X. Units are studs, rotations are degrees (like `Part.Orientation`).
Every item's `at` is the center of its bounding box.

## License

MIT. See [LICENSE](LICENSE).
