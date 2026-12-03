require "garnet-graphics"
require "garnet-jobs"

{% if flag?(:darwin) %}
  @[Link(ldflags: "#{__DIR__}/../native/build/libgarnet-effekseer.a #{__DIR__}/../native/build/vendor/core/libEffekseer.a")]
  @[Link("c++")]
{% elsif flag?(:win32) %}
  # MSVC's objects name their C++ runtime (msvcprt) themselves.
  @[Link(ldflags: "\"#{__DIR__}/../native/build/garnet-effekseer.lib\" \"#{__DIR__}/../native/build/Effekseer.lib\"")]
{% else %}
  @[Link(ldflags: "#{__DIR__}/../native/build/libgarnet-effekseer.a #{__DIR__}/../native/build/vendor/core/libEffekseer.a -lstdc++ -lpthread")]
{% end %}
lib GarnetEffekseer
  struct Quad
    positions : Float32[8]
    uvs : Float32[8]
    colors : UInt32[4]
    texture : Int32
    filter : Int32
    blend : Int32
    ribbon : Int32
    distortion : Int32
    displacement : Float32[4]
  end

  fun load = gef_load(bytes : UInt8*, size : Int32, capacity : Int32, error : UInt8*, error_size : Int32) : Void*
  fun free = gef_free(player : Void*)
  fun color_count = gef_color_count(player : Void*) : Int32
  fun texture_count = gef_texture_count(player : Void*) : Int32
  fun texture_path = gef_texture_path(player : Void*, index : Int32) : UInt16*
  fun play = gef_play(player : Void*, seed : Int32) : Bool
  fun update = gef_update(player : Void*, frames : Float32)
  fun alive = gef_alive(player : Void*) : Bool
  fun stop = gef_stop(player : Void*, drain : Bool)
  fun capture = gef_capture(player : Void*) : UInt8*
  fun quad_count = gef_quad_count(player : Void*) : Int32
  fun quads = gef_quads(player : Void*) : Quad*
end

module Garnet::Effekseer
  alias G = Garnet::Graphics

  # Base class for errors raised by `garnet-effekseer`, such as native load
  # failures or use of a closed asset or instance.
  class Error < Garnet::Error
  end

  enum TextureKind
    Color
    Distortion
  end

  alias Displacement = Tuple(G::DisplacementVector, G::DisplacementVector)

  record Particle, positions : StaticArray(Float32, 8), uvs : StaticArray(Float32, 8),
    colors : StaticArray(UInt32, 4), texture_index : Int32, filter : G::Filter, blend : G::DirectBlend, ribbon : Bool,
    displacement : Displacement? do
    def ribbon? : Bool
      ribbon
    end
  end

  class Frame
    getter drawing : G::Drawing

    def initialize(@particles : Array(Particle), @drawing)
    end

    def particles : Array(Particle)
      @particles.dup
    end
  end

  class Asset
    @bytes : Bytes
    @textures = [] of G::Texture
    @paths = [] of String

    def initialize(bytes : Bytes)
      initialize(bytes) { |path| raise Error.new("Missing texture resolver for #{path}") }
    end

    def initialize(bytes : Bytes, &resolve : String -> G::Texture)
      initialize(bytes, ->(path : String, _kind : TextureKind) { resolve.call(path) })
    end

    # Loads effect *bytes* and resolves texture paths through the supplied block.
    #
    # The block receives both the referenced path and its texture kind.
    def self.with_textures(bytes : Bytes, &resolve : String, TextureKind -> G::Texture) : Asset
      new(bytes, resolve)
    end

    # Loads an effect from *source* that references no textures.
    #
    # Raises `Error` when the effect references a texture; use the block forms.
    #
    # ```
    # asset = Garnet::Effekseer::Asset.load(Garnet::Content::FileSource.new("spark.efkefc"))
    # ```
    def self.load(source : Garnet::Content::Source) : Asset
      new(source.open(&.getb_to_end))
    end

    # Loads an effect from *source*, resolving texture paths through the block.
    def self.load(source : Garnet::Content::Source, &resolve : String -> G::Texture) : Asset
      new(source.open(&.getb_to_end), &resolve)
    end

    # Loads an effect from *source*. The block receives each texture path and kind.
    def self.with_textures(source : Garnet::Content::Source, &resolve : String, TextureKind -> G::Texture) : Asset
      new(source.open(&.getb_to_end), resolve)
    end

    protected def initialize(bytes : Bytes, resolve : Proc(String, TextureKind, G::Texture))
      @bytes = bytes.dup
      validate_format
      native = open(256)
      begin
        colors = GarnetEffekseer.color_count(native)
        GarnetEffekseer.texture_count(native).times do |index|
          path = String.from_utf16(GarnetEffekseer.texture_path(native, index))[0]
          kind = index < colors ? TextureKind::Color : TextureKind::Distortion
          texture = resolve.call(path, kind)
          if kind.distortion? && !texture.resource.info.color_space.linear?
            raise Error.new("Distortion texture #{path} requires linear channel data")
          end
          @paths << path
          @textures << texture
        end
      ensure
        GarnetEffekseer.free(native)
      end
    end

    def texture_paths : Array(String)
      @paths.dup
    end

    def instantiate(seed : Int32 = 0, capacity : Int32 = 4096) : Instance
      raise ArgumentError.new("Particle capacity must be in 1..65536") unless (1..65536).includes?(capacity)
      Instance.new(open(capacity), @textures, seed)
    end

    private def open(capacity : Int32)
      message = Bytes.new(512)
      native = GarnetEffekseer.load(@bytes, @bytes.size, capacity, message, message.size)
      raise Error.new(String.new(message.to_unsafe)) if native.null?
      native
    end

    private def validate_format
      if @bytes.size >= 8 && @bytes[0, 4] == "SKFE".to_slice
        unless (32..16_777_216).includes?(@bytes.size) && {7, 13}.includes?(IO::ByteFormat::LittleEndian.decode(UInt32, @bytes[4, 4]))
          raise Error.new("Expected legacy Effekseer runtime version 7 or 13")
        end
        return
      end
      unless (16..16_777_216).includes?(@bytes.size) && @bytes[0, 4] == "EFKE".to_slice
        raise Error.new("Expected an Effekseer EFKE container")
      end
      read_u32 = ->(offset : Int32) { IO::ByteFormat::LittleEndian.decode(UInt32, @bytes[offset, 4]) }
      raise Error.new("Unsupported EFKE container version") unless read_u32.call(4) == 0
      offset = 8
      runtime = false
      while offset < @bytes.size
        raise Error.new("Truncated EFKE chunk header") if @bytes.size - offset < 8
        size = read_u32.call(offset + 4)
        raise Error.new("Truncated EFKE chunk") if size > @bytes.size - offset - 8
        if !runtime && @bytes[offset, 4] == "BIN_".to_slice
          runtime = true
          unless size >= 8 && @bytes[offset + 8, 4] == "SKFE".to_slice && read_u32.call(offset + 12) == 1610
            raise Error.new("Expected Effekseer runtime version 1610")
          end
        end
        offset += 8 + size.to_i32
      end
      raise Error.new("Missing EFKE runtime chunk") unless runtime
    end
  end

  class Instance
    @owner = Thread.current
    # Reports whether `#advance` is a no-op. Instances start unpaused.
    getter? paused = false
    # Playhead since the effect started.
    getter time : Time::Span = Time::Span.zero

    protected def initialize(@native : Void*, @textures : Array(G::Texture), @seed : Int32)
      unless GarnetEffekseer.play(@native, seed)
        close
        raise Error.new("Effekseer could not start the effect")
      end
    end

    # Advances the effect by *delta* unless paused. Long deltas are simulated in
    # steps of at most one second.
    def advance(delta : Time::Span) : Nil
      raise ArgumentError.new("Effekseer delta must be nonnegative") if delta < Time::Span.zero
      return if paused?
      simulate(delta)
    end

    @[Deprecated("Pass the delta as a `Time::Span`.")]
    def advance(seconds : Float32) : Nil
      unless seconds.finite? && 0 <= seconds <= 1
        raise ArgumentError.new("Effekseer delta must be within 0..1 second")
      end
      return if paused?
      GarnetEffekseer.update(handle, seconds * 60_f32)
      @time += seconds.to_f64.seconds
    end

    # Holds the effect.
    def pause : Nil
      @paused = true
    end

    # Lets `#advance` move the effect again.
    def resume : Nil
      @paused = false
    end

    # Moves the effect to *time*. Seeking forward simulates the gap; seeking
    # backward restarts the effect with its seed and simulates from zero.
    def seek(time : Time::Span) : Nil
      raise ArgumentError.new("Effekseer seek time must be nonnegative") if time < Time::Span.zero
      if time < @time
        native = handle
        GarnetEffekseer.stop(native, false)
        GarnetEffekseer.update(native, 0_f32)
        raise Error.new("Effekseer could not restart the effect") unless GarnetEffekseer.play(native, @seed)
        @time = Time::Span.zero
      end
      simulate(time - @time)
    end

    private def simulate(delta : Time::Span) : Nil
      native = handle
      remaining = delta.total_seconds
      while remaining > 0
        step = {remaining, 1.0}.min
        GarnetEffekseer.update(native, (step * 60).to_f32)
        remaining -= step
      end
      @time += delta
    end

    def closed? : Bool
      @native.null?
    end

    def alive? : Bool
      GarnetEffekseer.alive(handle)
    end

    # Stops the effect. With *drain*, existing particles finish their lifetimes.
    def stop(drain = false)
      GarnetEffekseer.stop(handle, drain)
    end

    def snapshot : Frame
      native = handle
      error = GarnetEffekseer.capture(native)
      raise Error.new(String.new(error)) unless error.null?
      quads = GarnetEffekseer.quads(native)
      particles = Array(Particle).new(GarnetEffekseer.quad_count(native)) do |index|
        quad = quads[index]
        blend = case quad.blend
                when 1 then G::DirectBlend::SourceOver
                when 2 then G::DirectBlend::Additive
                when 4 then G::DirectBlend::Multiply
                else        raise Error.new("Unsupported sprite blend #{quad.blend}")
                end
        shift = if quad.distortion != 0
                  values = quad.displacement
                  {G::DisplacementVector.new(values[0], values[1]), G::DisplacementVector.new(values[2], values[3])}
                end
        Particle.new(quad.positions, quad.uvs, quad.colors, quad.texture, quad.filter == 0 ? G::Filter::Nearest : G::Filter::Linear, blend, quad.ribbon != 0, shift)
      end
      Frame.new(particles, drawing_for(particles))
    end

    # Frees the native effect instance. Call it on the owner thread.
    # Repeated calls have no effect.
    def close
      check_owner
      unless @native.null?
        GarnetEffekseer.free(@native)
        @native = Pointer(Void).null
      end
    end

    # Garbage-collection backstop: the free is queued on the owner thread's
    # `Garnet::ReleaseQueue` instead of running on whichever thread the
    # finalizer runs on.
    def finalize
      native = @native
      return if native.null?
      @native = Pointer(Void).null
      Garnet::ReleaseQueue.for(@owner).enqueue { GarnetEffekseer.free(native) }
    end

    private def check_owner
      raise Error.new("Effekseer used outside its owner thread") unless Thread.current == @owner
    end

    private def handle
      check_owner
      raise Error.new("Effekseer instance is closed") if @native.null?
      @native
    end

    private def drawing_for(particles : Array(Particle)) : G::Drawing
      operations = [] of G::DrawingOp
      particles.chunk { |particle| {particle.texture_index, particle.filter, particle.blend, particle.displacement} }.each do |(index, filter, blend, shift), batch|
        texture = index < 0 ? G::Drawing.white : @textures[index]
        positions = [] of Float32
        uvs = [] of Float32
        colors = [] of UInt32
        indices = [] of UInt32
        batch.each do |particle|
          base = colors.size.to_u32
          positions.concat(particle.positions)
          uvs.concat(particle.uvs)
          colors.concat(particle.colors)
          indices.concat({base, base + 1, base + 2, base + 2, base + 1, base + 3})
        end
        tint = shift ? displacement_tint(colors) : G::VertexTint.new(colors)
        mesh = G::Mesh.new(G::Stream(Float32).new(positions), G::Stream(Float32).new(uvs), G::Stream(UInt32).new(indices), tint)
        material = G::Material.new(G::TextureRegion.new(texture), G::Sampler.new(filter))
        draw = G::PrimitiveOp.new(G::MeshPrimitive.new(G::Draw.new(mesh, material, blend: blend)))
        if shift
          operations << G::DisplacementOp.new(G::Drawing.new([draw.as(G::DrawingOp)]), shift[0], shift[1], drawing_units: true)
        else
          operations << draw
        end
      end
      G::Drawing.new(operations)
    end

    # Convert Effekseer's gain on signed RG into two-color tint on unsigned
    # RG. Paired light/dark gains preserve the neutral midpoint.
    private def displacement_tint(colors : Array(UInt32)) : G::VertexTint
      light = [] of UInt32
      dark = [] of UInt32
      colors.each do |color|
        red = (255_u32 + (color >> 24)) // 2
        green = (255_u32 + ((color >> 16) & 255_u32)) // 2
        light << ((red << 24) | (green << 16) | (color & 255_u32))
        dark << (((255_u32 - red) << 24) | ((255_u32 - green) << 16))
      end
      G::VertexTint.new(light, dark)
    end
  end
end
