require "spec"
require "../src/garnet-effekseer"

private def dynamic_asset : Garnet::Effekseer::Asset
  Garnet::Effekseer::Asset.new(File.read("#{__DIR__}/fixtures/dynamic_inputs.efkefc").to_slice)
end

private def square_asset : Garnet::Effekseer::Asset
  Garnet::Effekseer::Asset.new(File.read("#{__DIR__}/fixtures/square_r.efkefc").to_slice)
end

private def laser_asset : Garnet::Effekseer::Asset
  Garnet::Effekseer::Asset.new(File.read("#{__DIR__}/fixtures/TriggerLaser.efkefc").to_slice) { Garnet::Graphics::Drawing.white }
end

# Advances *instance* one 60 Hz frame at a time. Effekseer spawns at most
# one generation step per update, so frame-sized steps spawn every square.
private def play(instance : Garnet::Effekseer::Instance, frames : Int32) : Nil
  frames.times { instance.advance((1 / 60.0).seconds) }
end

# Plays *instance* for 10 frames and returns the number of particles.
private def particles_after_spawn(instance : Garnet::Effekseer::Instance) : Int32
  play(instance, 10)
  instance.snapshot.particles.size
ensure
  instance.close
end

describe "Effekseer dynamic inputs" do
  it "starts from the effect's defaults and reports them per instance" do
    asset = dynamic_asset
    asset.default_dynamic_inputs.should eq(StaticArray[2_f32, 0_f32, 0_f32, 0_f32])
    instance = asset.instantiate
    begin
      instance.dynamic_inputs.should eq(asset.default_dynamic_inputs)
      instance.set_dynamic_input(3, 1.5_f32)
      instance.dynamic_input(3).should eq(1.5_f32)
      instance.dynamic_inputs = [7_f32, 8_f32]
      instance.dynamic_inputs.should eq(StaticArray[7_f32, 8_f32, 0_f32, 1.5_f32])
    ensure
      instance.close
    end
  end

  it "feeds spawn-time equations from instantiate and from setters before the first advance" do
    asset = dynamic_asset
    particles_after_spawn(asset.instantiate).should eq(2)
    particles_after_spawn(asset.instantiate(dynamic_inputs: [5_f32])).should eq(5)
    early = asset.instantiate
    early.set_dynamic_input(0, 1_f32)
    particles_after_spawn(early).should eq(1)
  end

  it "keeps live values once the generation count is fixed and across a backward seek" do
    instance = dynamic_asset.instantiate(dynamic_inputs: [3_f32])
    replay = dynamic_asset.instantiate(dynamic_inputs: [6_f32])
    begin
      play(instance, 10)
      instance.set_dynamic_input(0, 6_f32)
      play(instance, 10)
      instance.snapshot.particles.size.should eq(3)
      instance.seek((10 / 60.0).seconds)
      instance.dynamic_input(0).should eq(6_f32)
      replay.seek((10 / 60.0).seconds)
      instance.snapshot.particles.should eq(replay.snapshot.particles)
    ensure
      instance.close
      replay.close
    end
  end

  it "keeps the last value after the effect ends" do
    instance = square_asset.instantiate
    begin
      instance.set_dynamic_input(1, 4_f32)
      instance.stop
      instance.alive?.should be_false
      instance.dynamic_input(1).should eq(4_f32)
    ensure
      instance.close
    end
  end

  it "rejects bad indices and values" do
    asset = dynamic_asset
    expect_raises(ArgumentError, "4 dynamic inputs") { asset.instantiate(dynamic_inputs: Array.new(5, 0_f32)) }
    expect_raises(ArgumentError, "finite") { asset.instantiate(dynamic_inputs: [Float32::NAN]) }
    instance = asset.instantiate
    begin
      expect_raises(ArgumentError, "0...4") { instance.dynamic_input(4) }
      expect_raises(ArgumentError, "0...4") { instance.set_dynamic_input(-1, 0_f32) }
      expect_raises(ArgumentError, "finite") { instance.set_dynamic_input(0, Float32::INFINITY) }
    ensure
      instance.close
    end
  end
end

describe "Effekseer triggers" do
  it "lists the trigger indices an effect reacts to" do
    laser_asset.triggers.should eq([0])
    square_asset.triggers.should be_empty
  end

  it "changes the simulation only when the trigger is sent" do
    asset = laser_asset
    quiet = asset.instantiate(seed: 9)
    fired = asset.instantiate(seed: 9)
    begin
      quiet.advance((30 / 60.0).seconds)
      fired.advance((30 / 60.0).seconds)
      quiet.snapshot.particles.should eq(fired.snapshot.particles)
      fired.send_trigger(0).should be_true
      30.times do
        quiet.advance((1 / 60.0).seconds)
        fired.advance((1 / 60.0).seconds)
      end
      quiet.snapshot.particles.should_not eq(fired.snapshot.particles)
    ensure
      quiet.close
      fired.close
    end
  end

  it "refuses triggers outside the four slots and after the effect ends" do
    instance = laser_asset.instantiate
    begin
      expect_raises(ArgumentError, "0...4") { instance.send_trigger(4) }
      instance.stop
      instance.send_trigger(0).should be_false
    ensure
      instance.close
    end
  end
end

describe "Effekseer instance controls" do
  it "multiplies every particle color by the tint" do
    instance = square_asset.instantiate(seed: 1)
    plain = square_asset.instantiate(seed: 1)
    begin
      instance.color.should eq(Garnet::Color::WHITE)
      tint = Garnet::Color.rgba(255, 0, 0, 128)
      instance.color = tint
      instance.color.should eq(tint)
      instance.advance(0.1.seconds)
      plain.advance(0.1.seconds)
      tinted = instance.snapshot.particles.first.colors
      original = plain.snapshot.particles.first.colors
      tinted.each_with_index do |color, index|
        (color >> 16 & 0xFF).should eq(0)
        (color & 0xFF).to_i.should be_close((original[index] & 0xFF) * 128 // 255, 1)
      end
    ensure
      instance.close
      plain.close
    end
  end

  it "scales playback by speed without changing the host clock" do
    fast = dynamic_asset.instantiate(dynamic_inputs: [100_f32])
    normal = dynamic_asset.instantiate(dynamic_inputs: [100_f32])
    begin
      fast.speed.should eq(1_f32)
      fast.speed = 2_f32
      fast.speed.should eq(2_f32)
      play(fast, 5)
      play(normal, 5)
      fast.time.total_seconds.should be_close(5 / 60.0, 1e-6)
      fast.snapshot.particles.size.should be > normal.snapshot.particles.size
      fast.speed = 0_f32
      count = fast.snapshot.particles.size
      fast.advance(0.5.seconds)
      fast.snapshot.particles.size.should eq(count)
      expect_raises(ArgumentError, "speed") { fast.speed = -1_f32 }
    ensure
      fast.close
      normal.close
    end
  end

  it "hides the drawing while the simulation continues" do
    instance = dynamic_asset.instantiate(dynamic_inputs: [100_f32])
    begin
      play(instance, 5)
      instance.hide
      instance.visible?.should be_false
      play(instance, 5)
      frame = instance.snapshot
      frame.particles.should be_empty
      frame.drawing.should be_empty
      instance.show
      instance.snapshot.particles.size.should eq(10)
    ensure
      instance.close
    end
  end

  it "reports the layer on each frame and still captures every layer" do
    instance = square_asset.instantiate
    begin
      instance.layer.should eq(0)
      instance.layer = 5
      instance.advance(0.1.seconds)
      frame = instance.snapshot
      frame.layer.should eq(5)
      frame.particles.should_not be_empty
      expect_raises(ArgumentError, "layer") { instance.layer = 32 }
      instance.layer.should eq(5)
    ensure
      instance.close
    end
  end

  it "records the homing target and keeps it across a backward seek" do
    instance = square_asset.instantiate
    begin
      instance.target.should be_nil
      target = Garnet::Math::Vec3.new(1, 2, 3)
      instance.target = target
      instance.advance(0.2.seconds)
      instance.seek(Time::Span.zero)
      instance.target.should eq(target)
      expect_raises(ArgumentError, "finite") { instance.target = Garnet::Math::Vec3.new(Float32::NAN, 0, 0) }
    ensure
      instance.close
    end
  end

  it "refuses controls on a closed instance" do
    instance = square_asset.instantiate
    instance.close
    expect_raises(Garnet::Effekseer::Error, "closed") { instance.speed = 1_f32 }
    expect_raises(Garnet::Effekseer::Error, "closed") { instance.send_trigger(0) }
    expect_raises(Garnet::Effekseer::Error, "closed") { instance.dynamic_inputs }
  end
end
