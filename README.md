# Garnet Effekseer

`garnet-effekseer` runs the pinned Effekseer CPU simulation and publishes
immutable particle records and Garnet drawings. The native build links the
Effekseer core under its MIT license. Garnet issues all graphics commands.

```crystal
require "garnet-effekseer"

asset = Garnet::Effekseer::Asset.new(File.read("effect.efkefc").to_slice) do |path|
  textures.fetch(path) # application-provided Garnet::Graphics::Texture
end

effect = asset.instantiate(seed: 42)
begin
  effect.advance(1_f32 / 60)
  frame = effect.snapshot
  entity << Garnet::Graphics::Components::Picture.new(frame.drawing)
ensure
  effect.close
end
```

`Asset.load(source)`, `Asset.load(source) { |path| ... }` and
`Asset.with_textures(source) { |path, kind| ... }` read the effect from a
`Garnet::Content::Source` and otherwise match the byte constructors.

The example assumes the application has loaded the scene shard and owns the
entity, texture lookup, and frame clock. Advance each instance once per tick
and reuse its captured frame for multiple views. A frame survives the instance
that produced it. `stop` removes the effect immediately and `stop(drain: true)`
lets existing particles finish. All operations on a player belong to its owner
thread. An asset keeps a copy of the validated bytes and resolves dependencies
once. Each player has its own manager and parses its own native effect data.

## Controlling a playing effect

Each instance exposes the per-handle controls of the Effekseer manager:

```crystal
effect = asset.instantiate(seed: 7, dynamic_inputs: [0.5_f32]) # before the first update
effect.set_dynamic_input(1, 2_f32) # 4 slots: 0...DYNAMIC_INPUT_COUNT
effect.dynamic_inputs              # => StaticArray[0.5, 2.0, 0.0, 0.0]
effect.send_trigger(0)             # consumed by the next advance
effect.color = Garnet::Color.rgba(255, 128, 128, 255) # multiplied into every particle
effect.speed = 0.5_f32             # playback rate; #time still counts host time
effect.hide                        # snapshot draws nothing; simulation continues
effect.target = Garnet::Math::Vec3.new(0, 2, 0) # homing ("attraction to target") nodes
effect.layer = 3                   # reported as Frame#layer; every layer is captured
```

Dynamic inputs start at `Asset#default_dynamic_inputs` and keep their value
after the effect ends. Effekseer evaluates some dynamic equations when
particles spawn (pass `dynamic_inputs:` or set them before the first
`advance`) and others every update. A backward `seek` replays the effect with
the current inputs, color, speed, target and layer; triggers sent earlier are
not replayed. `pause`/`resume` hold the playhead as before.

For tools, an asset also reports `node_count` (nodes below the root), `term`
(minimum and maximum lifetime in 60 Hz frames, `infinite?` for looping
emitters), `triggers` (external trigger indices the effect reacts to) and
`dependencies` (color, normal and distortion textures, sounds, models,
materials and curves, by path). Effekseer has no names for dynamic inputs;
they are numbered.

## Supported profile

- EFKE container version 0 with runtime binary versions `1500` through `1810`
  (including Effekseer 1.6 `1610`, 1.7 `1710` and 1.8 `1800..1810`), plus raw
  `SKFE` legacy versions `7` and `13`.
- Node renderers: Sprites (all billboard modes including 3D camera-facing via
  `Instance#set_camera`), Ribbons (stretch and tiled UVs), Rings (radial
  tessellation with inner/center/outer colors and start/end fade), Tracks
  (connected width/color trails), Models (procedural and external mesh faces),
  and Effekseer 1.8 GPU Compute Particles (`Asset#gpu_emitters` metadata +
  deterministic CPU simulation fallback).
- Advanced renderer parameters preserved on each `Particle` and lowered into
  3D draws via `Frame#draws_3d`: alpha/UV-distortion/blend texture slots,
  `TextureBlendType`, `AlphaCutoff`, `SoftParticleDistance` (`soft_depth` +
  `reads_scene_depth`), `EmissiveScaling`, `ZWrite`, and back-distortion
  displacement passes.
- Packed per-corner color, color and linear distortion textures supplied by
  path, nearest/linear sampling, and normal, additive and multiply blending.
  Consecutive matching draws batch without changing callback order.
- Bounded container chunk reads, capped collector capacity and validated
  texture indices. Use trusted editor exports with the pinned native parser.

Run `cmake -S native -B native/build -DCMAKE_BUILD_TYPE=Release` and
`cmake --build native/build --config Release --parallel 6` from this shard, or
install it as a path dependency to use its postinstall hook. On Windows the
same commands need CMake and Visual Studio 2022 with the C++ workload; they
produce `native/build/garnet-effekseer.lib` and `native/build/Effekseer.lib`. The workspace
`scripts/check-composition` modes build the core and exercise deterministic
playback, ribbons and the shared GPU pixel fixture.

Fixture provenance at the [pinned commit](https://github.com/effekseer/Effekseer/tree/b5700082b49bc5f919610880dafddc90211a9a4e)
is `Examples/Resources/square_r.efkefc`, `Examples/Resources/TriggerLaser.efkefc`
and `Dev/Cpp/Test/Resource/Simple_Ribbon_Parent.efk`. They are copied unchanged.
`dynamic_inputs.efkefc` is generated from `square_r` by
`spec/fixtures/dynamic_inputs.cr` (see `spec/fixtures/README.md`). The distortion fixture retains one sprite subtree
from the upstream Benediction export.

For manual publication and scheduled ECS playback, see the optional [effekseer scene adapter](../effekseer-scene/README.md).
