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
    positions3d : Float32[12]
    uvs : Float32[8]
    colors : UInt32[4]
    texture : Int32
    alpha_texture : Int32
    uv_distortion_texture : Int32
    blend_texture : Int32
    texture_blend_type : Int32
    filter : Int32
    blend : Int32
    kind : Int32
    z_write : Int32
    distortion : Int32
    emissive_scale : Float32
    alpha_cutoff : Float32
    soft_particle_far : Float32
    soft_particle_near : Float32
    uv_distortion_intensity : Float32
    displacement : Float32[4]
  end

  struct GpuEmitterInfo
    emit_count : Int32
    emit_per_frame : Int32
    emit_shape : Int32
    render_shape : Int32
    blend : Int32
    z_write : Int32
    texture : Int32
    life_min : Float32
    life_max : Float32
    emissive : Float32
  end

  fun load = gef_load(bytes : UInt8*, size : Int32, capacity : Int32, error : UInt8*, error_size : Int32) : Void*
  fun free = gef_free(player : Void*)
  fun version = gef_version(player : Void*) : Int32
  fun color_count = gef_color_count(player : Void*) : Int32
  fun texture_count = gef_texture_count(player : Void*) : Int32
  fun texture_path = gef_texture_path(player : Void*, index : Int32) : UInt16*
  fun gpu_emitter_count = gef_gpu_emitter_count(player : Void*) : Int32
  fun gpu_emitters = gef_gpu_emitters(player : Void*) : GpuEmitterInfo*
  fun set_camera = gef_set_camera(player : Void*, rx : Float32, ry : Float32, rz : Float32,
                                  ux : Float32, uy : Float32, uz : Float32,
                                  fx : Float32, fy : Float32, fz : Float32)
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

  enum ParticleKind
    Sprite      = 0
    Ribbon      = 1
    Ring        = 2
    Track       = 3
    Model       = 4
    GpuParticle = 5
  end

  alias Displacement = Tuple(G::DisplacementVector, G::DisplacementVector)

  # Metadata extracted from an Effekseer 1.8 GPU compute particle node.
  record GpuEmitter,
    emit_count : Int32,
    emit_per_frame : Int32,
    emit_shape : Int32,
    render_shape : Int32,
    blend : G::DirectBlend,
    z_write : Bool,
    texture_index : Int32,
    life_min : Float32,
    life_max : Float32,
    emissive : Float32

  record Particle,
    positions : StaticArray(Float32, 8),
    positions3d : StaticArray(Float32, 12),
    uvs : StaticArray(Float32, 8),
    colors : StaticArray(UInt32, 4),
    texture_index : Int32,
    alpha_texture_index : Int32,
    uv_distortion_texture_index : Int32,
    blend_texture_index : Int32,
    texture_blend_type : Int32,
    filter : G::Filter,
    blend : G::DirectBlend,
    kind : ParticleKind,
    z_write : Bool,
    emissive_scale : Float32,
    alpha_cutoff : Float32,
    soft_particle_far : Float32,
    soft_particle_near : Float32,
    uv_distortion_intensity : Float32,
    displacement : Displacement? do
    def ribbon? : Bool
      kind.ribbon?
    end

    def ring? : Bool
      kind.ring?
    end

    def track? : Bool
      kind.track?
    end

    def model? : Bool
      kind.model?
    end

    def gpu_particle? : Bool
      kind.gpu_particle?
    end

    def z_write? : Bool
      z_write
    end
  end

  class Frame
    getter drawing : G::Drawing
    @textures : Array(G::Texture)

    def initialize(@particles : Array(Particle), @drawing, @textures = [] of G::Texture)
    end

    def particles : Array(Particle)
      @particles.dup
    end

    # Builds 3D particle `Draw3D` batches using each particle's 3D vertex
    # positions, soft-particle depth feathering, Z-write flag, alpha cutoff,
    # emissive scaling and blend mode.
    def draws_3d(transform : Garnet::Math::Mat4 = Garnet::Math::Mat4.identity) : Array(G::Draw3D)
      draws = [] of G::Draw3D
      @particles.chunk { |particle| batch_key_3d(particle) }.each do |key, batch|
        tex_idx, filter, blend, z_write, cutoff, soft_far, emissive = key
        texture = (tex_idx >= 0 && tex_idx < @textures.size) ? @textures[tex_idx] : G::Drawing.white
        mesh = build_mesh_3d(batch)
        alpha_mode = resolve_alpha_3d(blend, cutoff)
        tint = Garnet::Color.new(emissive, emissive, emissive, 1_f32)
        material = G::Material3D.new(
          tint: tint,
          texture: texture,
          sampler: G::Sampler3D.new(filter: filter),
          alpha: alpha_mode,
          cutoff: cutoff > 0_f32 ? cutoff : 0.5_f32,
          unlit: true,
          double_sided: true,
          casts_shadow: false,
          soft_depth: alpha_mode.translucent? ? soft_far : 0_f32,
          reads_scene_depth: alpha_mode.translucent? && soft_far > 0_f32,
          depth_write: z_write
        )
        draws << G::Draw3D.new(mesh, transform, material: material)
      end
      draws
    end

    private def batch_key_3d(particle : Particle)
      {
        particle.texture_index,
        particle.filter,
        particle.blend,
        particle.z_write?,
        particle.alpha_cutoff,
        particle.soft_particle_far,
        particle.emissive_scale,
      }
    end

    private def resolve_alpha_3d(blend : G::DirectBlend, cutoff : Float32) : G::Alpha3D
      return G::Alpha3D::Additive if blend.additive?
      return G::Alpha3D::Cutout if cutoff > 0_f32
      G::Alpha3D::Blend
    end

    private def build_mesh_3d(batch : Array(Particle)) : G::Mesh3D
      positions = Array(Float32).new(batch.size * 12)
      uvs = Array(Float32).new(batch.size * 8)
      colors = Array(Float32).new(batch.size * 16)
      indices = Array(UInt32).new(batch.size * 6)
      batch.each_with_index do |particle, idx|
        base = (idx * 4).to_u32
        12.times { |pos_i| positions << particle.positions3d[pos_i] }
        8.times { |uv_i| uvs << particle.uvs[uv_i] }
        4.times do |color_i|
          packed = particle.colors[color_i]
          colors << ((packed >> 24) & 0xFF_u32) / 255_f32
          colors << ((packed >> 16) & 0xFF_u32) / 255_f32
          colors << ((packed >> 8) & 0xFF_u32) / 255_f32
          colors << (packed & 0xFF_u32) / 255_f32
        end
        indices << base << (base + 1) << (base + 2) << (base + 2) << (base + 1) << (base + 3)
      end
      G::Mesh3D.new(
        G::Stream(Float32).new(positions),
        G::Stream(UInt32).new(indices),
        uvs: G::Stream(Float32).new(uvs),
        colors: G::Stream(Float32).new(colors)
      )
    end
  end

  class Asset
    # Supported Effekseer runtime binary versions (1.6, 1.7, 1.8 alpha..1810).
    SUPPORTED_EFKE_VERSIONS   = {1500_u32, 1600_u32, 1601_u32, 1602_u32, 1603_u32, 1604_u32, 1605_u32, 1606_u32, 1607_u32, 1608_u32, 1610_u32, 1700_u32, 1701_u32, 1702_u32, 1703_u32, 1704_u32, 1705_u32, 1706_u32, 1710_u32, 1800_u32, 1801_u32, 1802_u32, 1808_u32, 1810_u32}
    SUPPORTED_LEGACY_VERSIONS = {7_u32, 13_u32, 1500_u32, 1610_u32, 1710_u32, 1800_u32, 1801_u32, 1802_u32, 1808_u32, 1810_u32}

    getter runtime_version : Int32 = 0
    @bytes : Bytes
    @textures = [] of G::Texture
    @paths = [] of String
    @gpu_emitters = [] of GpuEmitter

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
        @runtime_version = GarnetEffekseer.version(native)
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
        read_gpu_emitters(native)
      ensure
        GarnetEffekseer.free(native)
      end
    end

    def texture_paths : Array(String)
      @paths.dup
    end

    def gpu_emitters : Array(GpuEmitter)
      @gpu_emitters.dup
    end

    def instantiate(seed : Int32 = 0, capacity : Int32 = 4096) : Instance
      raise ArgumentError.new("Particle capacity must be in 1..65536") unless (1..65536).includes?(capacity)
      Instance.new(open(capacity), @textures, seed)
    end

    private def read_gpu_emitters(native : Void*) : Nil
      count = GarnetEffekseer.gpu_emitter_count(native)
      return if count <= 0
      raw = GarnetEffekseer.gpu_emitters(native)
      count.times do |idx|
        info = raw[idx]
        @gpu_emitters << GpuEmitter.new(
          emit_count: info.emit_count,
          emit_per_frame: info.emit_per_frame,
          emit_shape: info.emit_shape,
          render_shape: info.render_shape,
          blend: Asset.map_blend(info.blend),
          z_write: info.z_write != 0,
          texture_index: info.texture,
          life_min: info.life_min,
          life_max: info.life_max,
          emissive: info.emissive
        )
      end
    end

    def self.map_blend(code : Int32) : G::DirectBlend
      case code
      when 0, 1 then G::DirectBlend::SourceOver
      when 2    then G::DirectBlend::Additive
      when 3    then G::DirectBlend::SourceOver
      when 4    then G::DirectBlend::Multiply
      else           raise Error.new("Unsupported sprite blend #{code}")
      end
    end

    private def open(capacity : Int32)
      message = Bytes.new(512)
      native = GarnetEffekseer.load(@bytes, @bytes.size, capacity, message, message.size)
      raise Error.new(String.new(message.to_unsafe)) if native.null?
      native
    end

    private def validate_format
      if @bytes.size >= 8 && @bytes[0, 4] == "SKFE".to_slice
        version = IO::ByteFormat::LittleEndian.decode(UInt32, @bytes[4, 4])
        unless (32..16_777_216).includes?(@bytes.size) && SUPPORTED_LEGACY_VERSIONS.includes?(version)
          raise Error.new("Expected legacy Effekseer runtime version 7, 13, or 1500..1810")
        end
        return
      end
      unless (16..16_777_216).includes?(@bytes.size) && @bytes[0, 4] == "EFKE".to_slice
        raise Error.new("Expected an Effekseer EFKE container")
      end
      validate_efke_chunks
    end

    private def validate_efke_chunks : Nil
      raise Error.new("Unsupported EFKE container version") unless read_u32(4) == 0
      offset = 8
      runtime = false
      while offset < @bytes.size
        raise Error.new("Truncated EFKE chunk header") if @bytes.size - offset < 8
        size = read_u32(offset + 4)
        raise Error.new("Truncated EFKE chunk") if size > @bytes.size - offset - 8
        if !runtime && @bytes[offset, 4] == "BIN_".to_slice
          runtime = true
          version = size >= 8 ? read_u32(offset + 12) : 0_u32
          unless size >= 8 && @bytes[offset + 8, 4] == "SKFE".to_slice && SUPPORTED_EFKE_VERSIONS.includes?(version)
            raise Error.new("Expected Effekseer runtime version 1610..1810, got #{version}")
          end
        end
        offset += 8 + size.to_i32
      end
      raise Error.new("Missing EFKE runtime chunk") unless runtime
    end

    private def read_u32(offset : Int32) : UInt32
      IO::ByteFormat::LittleEndian.decode(UInt32, @bytes[offset, 4])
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

    # Sets the 3D camera basis vectors so billboarded sprites, rings, tracks
    # and GPU particles face a 3D perspective camera.
    def set_camera(right : Garnet::Math::Vec3, up : Garnet::Math::Vec3, forward : Garnet::Math::Vec3) : Nil
      GarnetEffekseer.set_camera(handle, right.x, right.y, right.z, up.x, up.y, up.z, forward.x, forward.y, forward.z)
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
        blend = Asset.map_blend(quad.blend)
        shift = if quad.distortion != 0
                  values = quad.displacement
                  {G::DisplacementVector.new(values[0], values[1]), G::DisplacementVector.new(values[2], values[3])}
                end
        kind = ParticleKind.from_value?(quad.kind) || ParticleKind::Sprite
        Particle.new(
          quad.positions, quad.positions3d, quad.uvs, quad.colors,
          quad.texture, quad.alpha_texture, quad.uv_distortion_texture, quad.blend_texture,
          quad.texture_blend_type,
          quad.filter == 0 ? G::Filter::Nearest : G::Filter::Linear,
          blend, kind, quad.z_write != 0,
          quad.emissive_scale, quad.alpha_cutoff, quad.soft_particle_far, quad.soft_particle_near,
          quad.uv_distortion_intensity, shift
        )
      end
      Frame.new(particles, drawing_for(particles), @textures)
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
        texture = (index < 0 || index >= @textures.size) ? G::Drawing.white : @textures[index]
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
