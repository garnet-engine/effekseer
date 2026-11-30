require "spec"
require "../src/garnet-effekseer"

describe Garnet::Effekseer::Instance do
  it "advances with Time::Span, pauses and seeks forward and backward deterministically" do
    asset = Garnet::Effekseer::Asset.new(File.read("#{__DIR__}/fixtures/square_r.efkefc").to_slice)
    a = asset.instantiate(seed: 7)
    b = asset.instantiate(seed: 7)
    begin
      a.paused?.should be_false
      a.advance(250.milliseconds)
      b.advance(250.milliseconds)
      a.time.should eq(250.milliseconds)
      reference = b.snapshot.particles
      reference.should_not be_empty

      a.pause
      a.advance(250.milliseconds)
      a.time.should eq(250.milliseconds)
      a.snapshot.particles.should eq(reference)
      a.resume

      a.seek(1.second)
      a.time.should eq(1.second)
      a.seek(250.milliseconds)
      a.time.should eq(250.milliseconds)
      a.snapshot.particles.should eq(reference)

      a.advance(1.5.seconds)
      a.time.should eq(1.75.seconds)
    ensure
      a.close
      b.close
    end
  end
end
