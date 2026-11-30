require "spec"
require "../src/garnet-effekseer"

alias GE = Garnet::Effekseer
alias EFG = Garnet::Graphics

it "extracts deterministic CPU sprites and retains Garnet drawing snapshots" do
  asset = GE::Asset.new(File.read("#{__DIR__}/fixtures/square_r.efkefc").to_slice)
  a = asset.instantiate(seed: 123)
  b = asset.instantiate(seed: 123)
  begin
    a.advance(0.25_f32)
    b.advance(0.25_f32)
    first = a.snapshot
    first.particles.should_not be_empty
    first.particles.should eq(b.snapshot.particles)
    first.drawing.should_not be_empty
    a.advance(0.25_f32)
    first.particles.should eq(b.snapshot.particles)
    a.stop
    a.snapshot.particles.should be_empty
  ensure
    a.close
    b.close
  end
end

it "rejects a malformed container or unknown simulation version before native parsing" do
  original = File.read("#{__DIR__}/fixtures/square_r.efkefc").to_slice
  expect_raises(GE::Error, "chunk") { GE::Asset.new(original[0, 20]) }
  broken = original.dup
  offset = Slice.new(broken.to_unsafe, broken.size).to_a.each_cons(4).index { |window| window == [66_u8, 73_u8, 78_u8, 95_u8] }.not_nil!
  broken[offset + 12] = 0
  expect_raises(GE::Error, "1610") { GE::Asset.new(broken) }
end

it "extracts connected ribbon segments from the pinned legacy fixture" do
  paths = [] of String
  asset = GE::Asset.new(File.read("#{__DIR__}/fixtures/Simple_Ribbon_Parent.efk").to_slice) do |path|
    paths << path
    EFG::Drawing.white
  end
  player = asset.instantiate(seed: 1)
  begin
    5.times { player.advance(1_f32 / 6) }
    segments = player.snapshot.particles.select(&.ribbon?)
    segments.size.should be > 1
    segments.each_cons(2).any? do |pair|
      pair[0].positions.to_a[4, 4] == pair[1].positions.to_a[0, 4] &&
        pair[0].uvs.to_a[4, 4] == pair[1].uvs.to_a[0, 4]
    end.should be_true
    paths.should eq(asset.texture_paths)
  ensure
    player.close
  end
end

it "loads linear distortion data and publishes an animated displacement sprite" do
  bytes = File.read("#{__DIR__}/fixtures/Benediction_Distortion_Sprite.efk").to_slice
  texture = Garnet::Graphics::Texture.new(Garnet::Graphics::Image.new(1, 1, Bytes[255, 128, 0, 255],
    color_space: Garnet::Graphics::ColorSpace::Linear))
  paths = [] of String
  asset = Garnet::Effekseer::Asset.with_textures(bytes) do |path, kind|
    paths << path if kind.distortion?
    texture
  end
  paths.should eq(["Texture/ExperimentalBlur.png"])

  player = asset.instantiate(seed: 17)
  sprite = nil.as(Garnet::Effekseer::Particle?)
  90.times do
    player.advance(1_f32 / 60_f32)
    frame = player.snapshot
    if particle = frame.particles.find { |value| !value.displacement.nil? }
      frame.drawing.any? { |operation| operation.is_a?(Garnet::Graphics::DisplacementOp) }.should be_true
      sprite = particle
      break
    end
  end
  sprite.should_not be_nil
ensure
  player.try &.close
end

it "rejects missing render priority entries before starting playback" do
  bytes = File.read("#{__DIR__}/fixtures/Benediction_Distortion_Sprite.efk").to_slice.dup
  bytes[430] = 5_u8
  texture = EFG::Texture.new(EFG::Image.new(1, 1, Bytes[255, 128, 0, 255], color_space: EFG::ColorSpace::Linear))
  expect_raises(GE::Error, "parse") do
    GE::Asset.with_textures(bytes) { |_path, _kind| texture }
  end
end

it "loads effects from content sources" do
  bytes = File.read("#{__DIR__}/fixtures/square_r.efkefc").to_slice
  GE::Asset.load(Garnet::Content::MemorySource.new(bytes)).texture_paths.should be_empty
  ribbon = Garnet::Content::MemorySource.new(File.read("#{__DIR__}/fixtures/Simple_Ribbon_Parent.efk").to_slice)
  expect_raises(GE::Error, "Missing texture resolver") { GE::Asset.load(ribbon) }
  paths = [] of String
  GE::Asset.load(ribbon) { |path| paths << path; EFG::Drawing.white }
  kinds = [] of GE::TextureKind
  GE::Asset.with_textures(ribbon) { |_path, kind| kinds << kind; EFG::Drawing.white }
  kinds.size.should eq(paths.size)
  paths.should_not be_empty
end

it "roots effekseer errors in Garnet::Error" do
  GE::Error.new.should be_a(Garnet::Error)
end
