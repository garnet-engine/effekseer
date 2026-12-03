require "spec"
require "../src/garnet-effekseer"

private def build_efkefc_1810 : Bytes
  payload = IO::Memory.new
  payload.write("SKFE".to_slice)
  IO::ByteFormat::LittleEndian.encode(1810_u32, payload)
  # Color, normal, distortion, wave, model, material, curve, procedural model counts.
  8.times { IO::ByteFormat::LittleEndian.encode(0_i32, payload) }
  # Dynamic inputs, dynamic equations, renderingNodesCount, renderingNodesThreshold.
  4.times { IO::ByteFormat::LittleEndian.encode(0_i32, payload) }
  # Magnification, defaultRandomSeed, Culling.Shape (None).
  IO::ByteFormat::LittleEndian.encode(1.0_f32, payload)
  IO::ByteFormat::LittleEndian.encode(-1_i32, payload)
  IO::ByteFormat::LittleEndian.encode(0_i32, payload)
  # LOD distances (Version17Alpha3+).
  3.times { IO::ByteFormat::LittleEndian.encode(0.0_f32, payload) }
  # Root node (EffectNodeType::Root = -1) with 0 children.
  IO::ByteFormat::LittleEndian.encode(-1_i32, payload)
  IO::ByteFormat::LittleEndian.encode(0_i32, payload)
  bin = payload.to_slice

  container = IO::Memory.new
  container.write("EFKE".to_slice)
  IO::ByteFormat::LittleEndian.encode(0_u32, container)
  container.write("BIN_".to_slice)
  IO::ByteFormat::LittleEndian.encode(bin.size.to_u32, container)
  container.write(bin)
  container.to_slice
end

describe "Effekseer 1.8 (1810) and advanced renderer features" do
  it "accepts and parses Effekseer 1.8 (1810) EFKE containers" do
    bytes = build_efkefc_1810
    asset = Garnet::Effekseer::Asset.new(bytes)
    asset.runtime_version.should eq(1810)
    asset.gpu_emitters.should be_empty
    player = asset.instantiate(seed: 7)
    begin
      player.advance(16.milliseconds)
      player.snapshot.particles.should be_empty
    ensure
      player.close
    end
  end

  it "produces 3D draws and rotates billboards for a custom 3D camera basis" do
    asset = Garnet::Effekseer::Asset.new(File.read("#{__DIR__}/fixtures/square_r.efkefc").to_slice)
    asset.runtime_version.should eq(1610)
    default_player = asset.instantiate(seed: 42)
    rotated_player = asset.instantiate(seed: 42)
    begin
      rotated_player.set_camera(
        Garnet::Math::Vec3.new(0_f32, 0_f32, 1_f32),
        Garnet::Math::Vec3.new(0_f32, 1_f32, 0_f32),
        Garnet::Math::Vec3.new(-1_f32, 0_f32, 0_f32)
      )
      default_player.advance(250.milliseconds)
      rotated_player.advance(250.milliseconds)

      default_frame = default_player.snapshot
      rotated_frame = rotated_player.snapshot
      default_frame.particles.should_not be_empty
      # Default camera places billboard in XY (z == 0); rotated camera places it in ZY (z != 0).
      default_z = default_frame.particles.first.positions3d[2]
      rotated_z = rotated_frame.particles.first.positions3d[2]
      default_z.abs.should be < 0.01_f32
      rotated_z.abs.should be > 1.0_f32

      draws = rotated_frame.draws_3d
      draws.size.should eq(1)
      draws.first.mesh.vertex_count.should eq(rotated_frame.particles.size * 4)
      draws.first.material.unlit?.should be_true
    ensure
      default_player.close
      rotated_player.close
    end
  end

  it "maps soft particles, ZWrite, alpha cutoff, emissive scaling and extended kinds into Draw3D" do
    tex = Garnet::Graphics::Texture.new(Garnet::Graphics::Image.new(2, 2, Bytes.new(16, 255_u8)))
    soft_ring = Garnet::Effekseer::Particle.new(
      positions: StaticArray[0_f32, 0_f32, 1_f32, 0_f32, 0_f32, 1_f32, 1_f32, 1_f32],
      positions3d: StaticArray[0_f32, 0_f32, 0_f32, 1_f32, 0_f32, 0_f32, 0_f32, 1_f32, 0_f32, 1_f32, 1_f32, 0_f32],
      uvs: StaticArray[0_f32, 0_f32, 1_f32, 0_f32, 0_f32, 1_f32, 1_f32, 1_f32],
      colors: StaticArray[0xFFFFFFFF_u32, 0xFFFFFFFF_u32, 0xFFFFFFFF_u32, 0xFFFFFFFF_u32],
      texture_index: 0,
      alpha_texture_index: 0,
      uv_distortion_texture_index: -1,
      blend_texture_index: -1,
      texture_blend_type: 1,
      filter: Garnet::Graphics::Filter::Linear,
      blend: Garnet::Graphics::DirectBlend::Additive,
      kind: Garnet::Effekseer::ParticleKind::Ring,
      z_write: false,
      emissive_scale: 2.5_f32,
      alpha_cutoff: 0_f32,
      soft_particle_far: 1.25_f32,
      soft_particle_near: 0.1_f32,
      uv_distortion_intensity: 0.25_f32,
      displacement: nil
    )
    soft_ring.ring?.should be_true
    frame = Garnet::Effekseer::Frame.new([soft_ring], Garnet::Graphics::Drawing.new([] of Garnet::Graphics::DrawingOp), [tex])
    draws = frame.draws_3d
    draws.size.should eq(1)
    mat = draws.first.material
    mat.alpha.should eq(Garnet::Graphics::Alpha3D::Additive)
    mat.soft_depth.should be_close(1.25_f32, 1e-5_f32)
    mat.reads_scene_depth?.should be_true
    mat.depth_write?.should be_false
    mat.tint.red.should be_close(2.5_f32, 1e-5_f32)
  end
end
