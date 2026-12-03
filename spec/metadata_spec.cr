require "spec"
require "../src/garnet-effekseer"
require "./fixtures/dynamic_inputs"

describe "Effekseer asset metadata" do
  it "reproduces the committed dynamic input fixture from square_r" do
    source = File.read("#{__DIR__}/fixtures/square_r.efkefc").to_slice
    DynamicInputsFixture.build(source).should eq(File.read("#{__DIR__}/fixtures/dynamic_inputs.efkefc").to_slice)
  end

  it "describes the node tree, lifetime and defaults of a simple effect" do
    asset = Garnet::Effekseer::Asset.new(File.read("#{__DIR__}/fixtures/square_r.efkefc").to_slice)
    asset.node_count.should eq(1)
    asset.default_dynamic_inputs.should eq(StaticArray(Float32, 4).new(0_f32))
    asset.triggers.should be_empty
    term = asset.term
    term.min_frames.should eq(100)
    term.max_frames.should eq(100)
    term.infinite?.should be_false
    term.max.should eq((100 / 60.0).seconds)
    deps = asset.dependencies
    {deps.color_textures, deps.normal_textures, deps.distortion_textures, deps.sounds, deps.models, deps.materials, deps.curves}.each(&.should(be_empty))
  end

  it "lists every dependency by kind" do
    paths = [] of String
    asset = Garnet::Effekseer::Asset.new(File.read("#{__DIR__}/fixtures/TriggerLaser.efkefc").to_slice) do |path|
      paths << path
      Garnet::Graphics::Drawing.white
    end
    deps = asset.dependencies
    deps.color_textures.should eq(["Texture/LaserMain01.png", "Texture/Particle01.png", "Texture/Particle02.png"])
    deps.color_textures.should eq(paths)
    deps.distortion_textures.should be_empty
    deps.sounds.should be_empty
    asset.node_count.should be > 1
    asset.triggers.should eq([0])

    distortion = Garnet::Graphics::Texture.new(Garnet::Graphics::Image.new(1, 1, Bytes[255, 128, 0, 255],
      color_space: Garnet::Graphics::ColorSpace::Linear))
    benediction = Garnet::Effekseer::Asset.with_textures(File.read("#{__DIR__}/fixtures/Benediction_Distortion_Sprite.efk").to_slice) { distortion }
    benediction.dependencies.distortion_textures.should eq(["Texture/ExperimentalBlur.png"])
    benediction.node_count.should eq(4)
  end

  it "reports an infinite term as having no maximum" do
    term = Garnet::Effekseer::Term.new(0, Int32::MAX)
    term.infinite?.should be_true
    term.max.should be_nil
    term.min.should eq(Time::Span.zero)
  end
end
