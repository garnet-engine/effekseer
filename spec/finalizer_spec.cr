require "spec"
require "../src/garnet-effekseer"

describe "Effekseer finalizer" do
  it "queues the native free on the owner thread instead of running it where the GC finalizes" do
    asset = Garnet::Effekseer::Asset.new(File.read("#{__DIR__}/fixtures/square_r.efkefc").to_slice)
    queue = Garnet::ReleaseQueue.current
    Thread.new { 3.times { GC.collect } }.join
    queue.drain
    released = queue.released
    make = ->{ 16.times { asset.instantiate(seed: 1) }; nil }
    make.call
    Thread.new { 3.times { GC.collect } }.join
    queue.released.should eq(released)
    pending = queue.size
    pending.should be > 0
    Garnet::ReleaseQueue.drain_current.should eq(pending)
    queue.released.should eq(released + pending)
  end

  it "leaves nothing for the finalizer after an explicit close" do
    asset = Garnet::Effekseer::Asset.new(File.read("#{__DIR__}/fixtures/square_r.efkefc").to_slice)
    instance = asset.instantiate(seed: 1)
    queue = Garnet::ReleaseQueue.current
    queue.drain
    instance.close
    instance.finalize
    queue.size.should eq(0)
  end
end
