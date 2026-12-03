# Builds `dynamic_inputs.efkefc` from the upstream `square_r.efkefc`.
#
#     crystal run spec/fixtures/dynamic_inputs.cr -- --write
#
# The Effekseer Editor is the normal way to author dynamic inputs, but the
# only upstream effect that uses them is in an unlicensed test-data repository.
# This patch keeps the MIT `square_r` effect (runtime version 1610: one sprite
# node that spawns one square per frame, each living 100 frames) and changes
# its runtime chunk so:
#
# - the default dynamic inputs are `{2, 0, 0, 0}`;
# - one dynamic equation exists: a local-phase script with no operators whose
#   four outputs read the four dynamic inputs (`@O = @In`);
# - the sprite node's maximum generation count uses that equation, so the
#   effect spawns `dynamic input 0` squares. Effekseer evaluates it when the
#   node's instance group starts, at the effect's first update.
#
# The editor (`EDIT`) chunk and the legacy 1500 runtime chunk are dropped so
# nothing disagrees with the patched runtime data. `spec/metadata_spec.cr`
# checks that this script reproduces the committed file.
module DynamicInputsFixture
  DEFAULTS = {2_f32, 0_f32, 0_f32, 0_f32}

  def self.build(square_r : Bytes) : Bytes
    info = chunk(square_r, "INFO")
    runtime = chunk(square_r, "BIN_")
    raise "Expected square_r runtime version 1610" unless u32(runtime, 4) == 1610
    raise "Expected four zero dynamic inputs and no equations" unless u32(runtime, 40) == 4 && runtime[44, 20].all?(&.zero?)
    raise "Expected the sprite's 80-byte common values" unless u32(runtime, 104) == 80 && i32(runtime, 108) == -1

    patched = IO::Memory.new
    patched.write(runtime[0, 44])
    DEFAULTS.each { |value| write(patched, value) }
    write(patched, 1_i32) # dynamic equation count
    script = equation
    write(patched, script.size.to_i32)
    patched.write(script)
    patched.write(runtime[64, 44])
    write(patched, 0_i32) # RefEqMaxGeneration: equation 0
    patched.write(runtime[112, runtime.size - 112])

    container = IO::Memory.new
    container.write("EFKE".to_slice)
    write(container, 0_u32)
    {"INFO" => info, "BIN_" => patched.to_slice}.each do |tag, body|
      container.write(tag.to_slice)
      write(container, body.size.to_u32)
      container.write(body)
    end
    container.to_slice
  end

  # Effekseer InternalScript: version, running phase (1 = local), register
  # count, operator count, then four output registers. 0x1000 + n reads
  # dynamic input n.
  private def self.equation : Bytes
    io = IO::Memory.new
    {0, 1, 0, 0, 0x1000, 0x1001, 0x1002, 0x1003}.each { |value| write(io, value.to_i32) }
    io.to_slice
  end

  private def self.chunk(bytes : Bytes, tag : String) : Bytes
    offset = 8
    while offset + 8 <= bytes.size
      size = u32(bytes, offset + 4).to_i32
      return bytes[offset + 8, size] if bytes[offset, 4] == tag.to_slice
      offset += 8 + size
    end
    raise "Missing #{tag} chunk"
  end

  private def self.u32(bytes : Bytes, offset : Int32) : UInt32
    IO::ByteFormat::LittleEndian.decode(UInt32, bytes[offset, 4])
  end

  private def self.i32(bytes : Bytes, offset : Int32) : Int32
    IO::ByteFormat::LittleEndian.decode(Int32, bytes[offset, 4])
  end

  private def self.write(io : IO, value) : Nil
    IO::ByteFormat::LittleEndian.encode(value, io)
  end
end

if ARGV.includes?("--write")
  source = File.read("#{__DIR__}/square_r.efkefc").to_slice
  File.write("#{__DIR__}/dynamic_inputs.efkefc", DynamicInputsFixture.build(source))
end
