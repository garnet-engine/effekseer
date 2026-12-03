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
is `Examples/Resources/square_r.efkefc` and
`Dev/Cpp/Test/Resource/Simple_Ribbon_Parent.efk`. Both are copied unchanged. The distortion fixture retains one sprite subtree
from the upstream Benediction export.

For manual publication and scheduled ECS playback, see the optional [effekseer scene adapter](../effekseer-scene/README.md).
