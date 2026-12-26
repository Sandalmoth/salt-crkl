const std = @import("std");

pub const Vulkan = @import("VulkanContext.zig");

pub const Window = *anyopaque;

pub const DeviceAddress = enum(u64) { nil = 0, _ };

pub fn DevicePointer(comptime T: type) type {
    _ = T;
    return struct {
        const Self = @This();

        const nil: Self = .{ .addr = .nil };

        addr: DeviceAddress,

        fn deviceAddress(self: Self) DeviceAddress {
            return self.addr;
        }
    };
}

pub fn DeviceSlice(comptime T: type) type {
    return struct {
        const Self = @This();

        const empty = .{
            .ptr = .nil,
            .len = 0,
        };

        ptr: DevicePointer(T),
        len: u64,

        pub fn at(self: Self, index: u64) DevicePointer(T) {
            std.debug.assert(index < self.len);
            return .{ .addr = @fromBackingInt(@backingInt(self.ptr.addr) + @sizeOf(T) * index) };
        }

        pub fn slice(self: Self, begin: u64, end: u64) Self {
            std.debug.assert(begin <= end and end <= slice.len);
            return .{
                .ptr = .{ .addr = @backingInt(self.ptr.addr) + @sizeOf(T) * begin },
                .len = end - begin,
            };
        }

        fn deviceAddress(self: Self) DeviceAddress {
            return self.ptr.addr;
        }
    };
}

pub const TextureCreateInfo = struct {
    usage: TextureUsage,
    format: Format,
    texture_type: TextureType,
    mip_levels: u32 = 1,
    size: [3]u32, // x, y, z or layer_count
    samples: SampleCount = .count_1,
    views: []const ViewCreateInfo = &.{},
    name: [:0]const u8 = &.{},
};

pub const Texture = enum(u32) {
    nil = ~@as(u32, 0),
    _,

    pub fn view(texture: Texture) View {
        return @fromBackingInt(@intCast(@backingInt(texture)));
    }

    pub fn addr(texture: Texture) u20 {
        return texture.view.addr();
    }
};

pub const ViewCreateInfo = struct {
    view_type: ?ViewType = null,
    format: ?Format = null,
    swizzle: ViewSwizzle = .{},
    range: ?ViewRange,
    name: [:0]const u8 = &.{},
};

pub const View = enum(u32) {
    nil = ~@as(u32, 0),
    _,

    pub fn addr(view: View) u20 {
        return @intCast(@backingInt(view) & ((1 << 20) - 1));
    }
};

pub const SamplerCreateInfo = struct {
    mag_filter: Filter,
    min_filter: Filter,
    mipmap_filter: Filter,
    address_mode_u: AddressMode,
    address_mode_v: AddressMode,
    address_mode_w: AddressMode,
    mip_lod_bias: f32 = 0.0,
    max_anisotropy: ?f32 = null,
    compare_op: ?CompareOp = null,
    min_lod: f32 = 0.0,
    max_lod: ?f32 = null,
    name: [:0]const u8 = &.{},
};

pub const Sampler = enum(u32) {
    nil = ~@as(u32, 0),
    _,

    pub fn addr(sampler: Sampler) u10 {
        return @backingInt(sampler) & ((1 << 10) - 1);
    }
};

pub const GraphicsPipelineCreateInfo = struct {
    vertex_shader: Shader,
    fragment_shader: ?Shader,
    polygon_mode: PolygonMode = .fill,
    multisample: MultisampleState = .{},
    color_attachments: []const ColorAttachment,
    depth_attachment_format: ?Format,
    stencil_attachment_format: ?Format,
    name: [:0]const u8 = &.{},
};

pub const GraphicsPipeline = enum(u32) { nil = ~@as(u32, 0), _ };

pub const ComputePipelineCreateInfo = struct {
    shader: *const Shader,
    local_size: [3]u32,
    name: [:0]const u8 = &.{},
};

pub const ComputePipeline = enum(u32) { nil = ~@as(u32, 0), _ };

pub const SwapchainCreateInfo = struct {
    name: [:0]const u8 = &.{},
    window: Window,
    present_mode: PresentMode = .fifo,
    composition: Composition = .sdr,
};

pub const Swapchain = enum(u32) { nil = ~@as(u32, 0), _ };

pub const ShaderCreateInfo = struct {
    stage: ShaderStage,
    src: []const u32,
    name: [:0]const u8 = &.{},
};

pub const Shader = enum(u32) { nil = ~@as(u32, 0), _ };

pub const MultisampleState = struct {
    sample_count: SampleCount = .count_1,
    enable_alpha_to_coverage: bool = false,
};

pub const TextureUsage = struct {
    storage: bool = false,
    sampled: bool = false,
    transfer_src: bool = false,
    transfer_dst: bool = false,
    attachment: bool = false, // color or depth_stencil is inferred based on format
};

pub const ColorWriteMask = struct {
    r: bool = true,
    g: bool = true,
    b: bool = true,
    a: bool = true,
};

pub const BlendState = struct {
    src_color_blend_factor: BlendFactor,
    dst_color_blend_factor: BlendFactor,
    color_blend_op: BlendOp,
    src_alpha_blend_factor: BlendFactor,
    dst_alpha_blend_factor: BlendFactor,
    alpha_blend_op: BlendOp,
};

pub const ColorAttachment = struct {
    format: Format,
    color_write_mask: ColorWriteMask = .{},
    blend_state: ?BlendState = null,
};

pub const AddressMode = enum {
    repeat,
    mirrored_repeat,
    clamp_to_edge,
};

pub const BlendFactor = enum {
    zero,
    one,
    src_color,
    one_minus_src_color,
    dst_color,
    one_minus_dst_color,
    src_alpha,
    one_minus_src_alpha,
    dst_alpha,
    one_minus_dst_alpha,
    constant_color,
    one_minus_constant_color,
    constant_alpha,
    one_minus_constant_alpha,
    src_alpha_saturate,
};

pub const BlendOp = enum {
    add,
    subtract,
    reverse_subtract,
    min,
    max,
};

pub const CompareOp = enum {
    never,
    less,
    equal,
    less_or_equal,
    greater,
    not_equal,
    greater_or_equal,
    always,
};

pub const ShaderStage = enum { vertex, fragment, compute };

pub const PresentMode = enum {
    fifo,
    mailbox,
};

pub const Composition = enum {
    sdr,
};

pub const StagingAllocatorUsage = enum {
    upload,
    download,
};

pub const Filter = enum {
    nearest,
    linear,
};

pub const TextureType = enum {
    texture_2d,
    texture_3d,
    texture_cube,
    texture_2d_array,
    texture_cube_array,
};

pub const Format = enum {
    r8g8b8a8_unorm,
    r8g8b8a8_srgb,
    r16g16b16a16_sfloat,
    r32_uint,
    s8_uint,
    d16_unorm,
    d24_unorm_s8_uint,
    d32_sfloat,
    d32_sfloat_s8_uint,
    // TODO check for other particularly useful and well supported formats
};

pub const PolygonMode = enum {
    fill,
    line,
    point,
};

pub const SampleCount = enum {
    count_1,
    count_2,
    count_4,
    count_8,
    count_16,
};

pub const Aspect = enum {
    depth,
    stencil,
};

pub const ViewRange = struct {
    base_mip_level: u32,
    level_count: u32,
    base_array_layer: u32,
    layer_count: u32,
    aspect: ?Aspect = null,
};

pub const ViewSwizzle = struct {
    const Component = enum {
        zero,
        one,
        r,
        g,
        b,
        a,
    };
    r: Component = .r,
    g: Component = .g,
    b: Component = .b,
    a: Component = .a,
};

pub const ViewType = enum {
    view_2d,
    view_3d,
    view_cube,
    view_2d_array,
    view_cube_array,
};

pub const TextureRegion = struct {
    bounds: [2][3]u32,
    mip_level: u32,
};

pub const TextureCopyRegion = struct {
    src_offset: [3]u32,
    src_mip_level: u32,
    dst_offset: [3]u32,
    dst_mip_level: u32,
    extent: [3]u32,
    aspect: ?Aspect = null,
};

pub const BlitRegion = struct {
    bounds: [2][3]i32,
    mip_level: u32,
};

pub const RenderAttachment = struct {
    view: View,
    load_op: LoadOp,
    store_op: StoreOp,
    clear_value: ?ClearValue = null,
};

pub const ClearValue = union(enum) {
    color: union(enum) {
        float: [4]f32,
        int: [4]i32,
        uint: [4]u32,
    },
    depth_stencil: struct {
        depth: f32,
        stencil: u8,
    },

    pub fn float(values: [4]f32) ClearValue {
        return .{ .color = .{ .float = values } };
    }
    pub fn int(values: [4]i32) ClearValue {
        return .{ .color = .{ .int = values } };
    }
    pub fn uint(values: [4]u32) ClearValue {
        return .{ .color = .{ .uint = values } };
    }
    pub fn depthStencil(depth: f32, stencil: u8) ClearValue {
        return .{ .depth_stencil = .{ .depth = depth, .stencil = stencil } };
    }
};

pub const LoadOp = enum {
    load,
    clear,
    dont_care,
};

pub const StoreOp = enum {
    store,
    dont_care,
    none,
};

pub const DynamicState = struct {
    viewport: Viewport,
    scissor: Scissor,
    input_assembly: InputAssemblyState = .{},
    rasterization: RasterizationState = .{},
    depth_stencil: DepthStencilState = .{},
    blend_constants: [4]f32 = .{ 0.0, 0.0, 0.0, 0.0 },
};

pub const Viewport = extern struct {
    x: f32 = 0.0,
    y: f32 = 0.0,
    width: f32,
    height: f32,
    min_depth: f32,
    max_depth: f32,
};

pub const Scissor = extern struct {
    x: i32 = 0,
    y: i32 = 0,
    width: u32,
    height: u32,
};

pub const PrimitiveTopology = enum {
    point_list,
    line_list,
    line_strip,
    triangle_list,
    triangle_strip,
    triangle_fan,
};

pub const InputAssemblyState = struct {
    primitive_topology: PrimitiveTopology = .triangle_list,
    enable_primitive_restart: bool = false,
};

pub const CullMode = struct {
    front: bool = false,
    back: bool = false,
};

pub const FrontFace = enum {
    counter_clockwise,
    clockwise,
};

pub const DepthBias = struct {
    constant_factor: f32,
    clamp: f32,
    slope_factor: f32,
};

pub const RasterizationState = struct {
    cull_mode: CullMode = .{ .back = true },
    front_face: FrontFace = .counter_clockwise,
    depth_bias: ?DepthBias = null,
};

pub const StencilOp = enum {
    keep,
    zero,
    replace,
    increment_and_clamp,
    decrement_and_clamp,
    invert,
    increment_and_wrap,
    decrement_and_wrap,
};

pub const StencilOpState = struct {
    fail_op: StencilOp,
    pass_op: StencilOp,
    depth_fail_op: StencilOp,
    compare_op: CompareOp,
    compare_mask: u32 = 0xFFFFFFFF,
    write_mask: u32 = 0xFFFFFFFF,
    reference: u32 = 0x00000000,
};

pub const StencilState = struct {
    front: StencilOpState,
    back: StencilOpState,
};

pub const DepthStencilState = struct {
    depth_test: ?CompareOp = .greater,
    enable_depth_write: bool = true,
    stencil_test: ?StencilState = null,
};

pub const DrawIndexedIndirectCommand = extern struct {
    index_count: u32,
    instance_count: u32,
    first_index: u32,
    _vertex_offset: i32 = 0, // not supported
    _first_instance: u32 = 0, // not supported
};

pub const DispatchIndirectCommand = extern struct {
    x: u32,
    y: u32,
    z: u32,
};

pub const Fence = enum(u64) { _ };

const Stages = struct {
    vertex: bool = false,
    fragment: bool = false,
    compute: bool = false,
};

const Access = enum {
    read,
    read_write,
};

pub const Context = struct {
    pub const Error = error{
        Platform,
        OutOfMemory,
        OutOfDeviceMemory,
        Unsupported,
        Invalid,
        Timeout,
        DeviceLost,
        Unknown,
    };

    pub const VTable = struct {
        createSwapchain: *const fn (*anyopaque, SwapchainCreateInfo) Error!Swapchain,
        destroySwapchain: *const fn (*anyopaque, Swapchain) void,
        acquireSwapchain: *const fn (*anyopaque, Swapchain, u64) Error!?[2]u32,

        createTexture: *const fn (*anyopaque, TextureCreateInfo, []View) Error!Texture,
        createSampler: *const fn (*anyopaque, SamplerCreateInfo) Error!Sampler,
        createShader: *const fn (*anyopaque, ShaderCreateInfo) Error!Shader,
        createGraphicsPipeline: *const fn (*anyopaque, GraphicsPipelineCreateInfo) Error!GraphicsPipeline,
        createComputePipeline: *const fn (*anyopaque, ComputePipelineCreateInfo) Error!ComputePipeline,

        destroyTexture: *const fn (*anyopaque, Texture) void,
        destroySampler: *const fn (*anyopaque, Sampler) void,
        destroyShader: *const fn (*anyopaque, Shader) void,
        destroyGraphicsPipeline: *const fn (*anyopaque, GraphicsPipeline) void,
        destroyComputePipeline: *const fn (*anyopaque, ComputePipeline) void,

        stagingAllocator: *const fn (*anyopaque, StagingAllocatorUsage) std.mem.Allocator,
        invalidate: *const fn (*anyopaque, []const u8) void, // for download staging allocator, call before reading, possibly a noop

        alloc: *const fn (*anyopaque, u64, u64) Error!DeviceAddress, // size, alignment
        free: *const fn (*anyopaque, DeviceAddress) void,

        acquireCommandList: *const fn (*anyopaque, std.mem.Allocator) Error!CommandList,
        submit: *const fn (*anyopaque, []const CommandList) Error!Fence,

        wait: *const fn (*anyopaque, Fence, u64) Error!void,

        // some more things to consider
        // textureSupported
    };

    ptr: *anyopaque,
    vtable: *const VTable,

    pub fn createSwapchain(ctx: Context, create_info: SwapchainCreateInfo) Error!Swapchain {
        return ctx.vtable.createSwapchain(ctx.ptr, create_info);
    }
    pub fn destroySwapchain(ctx: Context, swapchain: Swapchain) void {
        ctx.vtable.destroySwapchain(ctx.ptr, swapchain);
    }
    pub fn acquireSwapchain(ctx: Context, swapchain: Swapchain, timeout: u64) Error!?[2]u32 {
        return ctx.vtable.acquireSwapchain(ctx.ptr, swapchain, timeout);
    }
    pub fn createShader(ctx: Context, create_info: ShaderCreateInfo) Error!Shader {
        return ctx.vtable.createShader(ctx.ptr, create_info);
    }
    pub fn destroyShader(ctx: Context, shader: Shader) void {
        ctx.vtable.destroyShader(ctx.ptr, shader);
    }
    pub fn createGraphicsPipeline(ctx: Context, create_info: GraphicsPipelineCreateInfo) Error!GraphicsPipeline {
        return ctx.vtable.createGraphicsPipeline(ctx.ptr, create_info);
    }
    pub fn destroyGraphicsPipeline(ctx: Context, pipeline: GraphicsPipeline) void {
        ctx.vtable.destroyGraphicsPipeline(ctx.ptr, pipeline);
    }
    pub fn stagingAllocator(ctx: Context, usage: StagingAllocatorUsage) std.mem.Allocator {
        return ctx.vtable.stagingAllocator(ctx.ptr, usage);
    }
    pub fn createTexture(ctx: Context, create_info: TextureCreateInfo, out_views: []View) Error!Texture {
        return ctx.vtable.createTexture(ctx.ptr, create_info, out_views);
    }
    pub fn destroyTexture(ctx: Context, texture: Texture) void {
        ctx.vtable.destroyTexture(ctx.ptr, texture);
    }
    pub fn alloc(ctx: Context, comptime T: type, count: usize) Error!DeviceSlice(T) {
        std.debug.assert(@alignOf(T) <= 64); // TODO support any alignment
        const addr = try ctx.vtable.alloc(ctx.ptr, count * @sizeOf(T), @alignOf(T));
        return .{ .ptr = .{ .addr = addr }, .len = count };
    }
    pub fn free(ctx: Context, memory: anytype) void {
        return ctx.vtable.free(ctx.ptr, memory.deviceAddress());
    }
    pub fn acquireCommandList(ctx: Context, arena: std.mem.Allocator) Error!CommandList {
        return ctx.vtable.acquireCommandList(ctx.ptr, arena);
    }
    pub fn submit(ctx: Context, command_lists: []const CommandList) Error!Fence {
        return ctx.vtable.submit(ctx.ptr, command_lists);
    }
    pub fn wait(ctx: Context, fence: Fence, timeout: u64) Error!void {
        return ctx.vtable.wait(ctx.ptr, fence, timeout);
    }
};

pub const CommandList = struct {
    pub const Error = error{
        OutOfMemory,
    };

    pub const VTable = struct {
        // in principle anything could fail (from e.g. out of memory when appending the command)
        // but such failures will just error on submit instead to make the handling easier
        // device addresses are used to replace buffer ids and offsets
        // they can be translated on the backend into buffer + offset (probably using like a segment tree)

        // copies to/from upload/download staging buffers (from a stagingAllocator)
        // (which are handled via mapped as []u8 cpu memory)
        upload: *const fn (*anyopaque, []const u8, DeviceAddress) void,
        download: *const fn (*anyopaque, DeviceAddress, []const u8) void,
        textureUpload: *const fn (*anyopaque, []const u8, Texture, TextureRegion) void,
        textureDownload: *const fn (*anyopaque, Texture, TextureRegion, []u8) void,

        // copies between gpu side buffers or textures
        copy: *const fn (*anyopaque, DeviceAddress, DeviceAddress, u64) void, // src_dev_addr, dst_dev_addr, size
        textureCopy: *const fn (*anyopaque, Texture, Texture, TextureCopyRegion) void,
        blit: *const fn (*anyopaque, *const Texture, BlitRegion, Texture, BlitRegion, Filter) void,

        // put data in a temporary buffer with lifetime equal to this command buffer
        // return a device address, replaces uniforms and "single use" streamed buffers
        stream: *const fn (*anyopaque, []const u8) Error!DeviceAddress,

        beginRenderPass: *const fn (*anyopaque, []const RenderAttachment, ?RenderAttachment, ?RenderAttachment) void,
        bindGraphicsPipeline: *const fn (*anyopaque, GraphicsPipeline, DynamicState) void,
        // takes a single gpu pointer for data (which could be in a buffer or from pushTmp)
        // we don't need to specify an instance buffer or offset, just use a device address
        drawIndexed: *const fn (*anyopaque, DeviceAddress, DeviceAddress, u32, u32) void, // root_data index_dev_addr index_count instance_count
        // note that we assume stride == @sizeOf(DrawIndexedIndirectCommand), a packed buffer
        drawIndexedIndirect: *const fn (*anyopaque, DeviceAddress, DeviceAddress, DeviceAddress, u32) void, // root_data, index_dev_addr, indirect_dev_addr, draw_count
        drawIndexedIndirectCount: *const fn (*anyopaque, DeviceAddress, DeviceAddress, DeviceAddress, DeviceAddress, u32) void, // root_data, index_dev_addr, indirect_dev_addr, count_dev_addr, max_count
        endRenderPass: *const fn (*anyopaque) void,

        beginComputePass: *const fn (*anyopaque) void,
        bindComputePipeline: *const fn (*anyopaque, ComputePipeline) void,
        dispatch: *const fn (*anyopaque, DeviceAddress, u32, u32, u32) void, // root_data x y z
        dispatchIndirect: *const fn (*anyopaque, DeviceAddress, DeviceAddress) void, // root_data indirect_dev_addr
        endComputePass: *const fn (*anyopaque) void,

        present: *const fn (*anyopaque, View, Swapchain) void,

        sync: *const fn (*anyopaque, Stages, Access) void,
        // sync_texture is needed if you used a texture as a render target
        syncTexture: *const fn (*anyopaque, Texture, Stages, Access, bool) void, // bool is whether to discard contents

        // some more things to consider
        // debugLabel
        // timestamp
    };

    ptr: *anyopaque,
    vtable: *const VTable,

    pub fn upload(
        command_list: CommandList,
        comptime T: type,
        src: []const T,
        dst: DeviceSlice(T),
    ) void {
        std.debug.assert(src.len <= dst.len);
        command_list.vtable.upload(command_list.ptr, std.mem.sliceAsBytes(src), dst.deviceAddress());
    }

    pub fn present(
        command_list: CommandList,
        view: View,
        swapchain: Swapchain,
    ) void {
        command_list.vtable.present(command_list.ptr, view, swapchain);
    }

    pub fn beginRenderPass(
        command_list: CommandList,
        color_attachments: []const RenderAttachment,
        depth_attachment: ?RenderAttachment,
        stencil_attachment: ?RenderAttachment,
    ) void {
        command_list.vtable.beginRenderPass(
            command_list.ptr,
            color_attachments,
            depth_attachment,
            stencil_attachment,
        );
    }

    pub fn bindGraphicsPipeline(
        command_list: CommandList,
        pipeline: GraphicsPipeline,
        dynamic_state: DynamicState,
    ) void {
        command_list.vtable.bindGraphicsPipeline(command_list.ptr, pipeline, dynamic_state);
    }

    /// takes data by value
    pub fn stream(
        command_list: CommandList,
        data: anytype,
    ) Error!DeviceAddress {
        const T = @TypeOf(data);
        if (@typeInfo(T) == .pointer) {
            @compileError("stream copies data by value");
        }
        return command_list.vtable.stream(command_list.ptr, std.mem.asBytes(&data));
    }

    pub fn drawIndexed(
        command_list: CommandList,
        root_data: DeviceAddress,
        index_buffer: DeviceSlice(u32),
        instance_count: u32,
    ) void {
        command_list.vtable.drawIndexed(
            command_list.ptr,
            root_data,
            index_buffer.ptr.addr,
            @intCast(index_buffer.len),
            instance_count,
        );
    }

    pub fn endRenderPass(
        command_list: CommandList,
    ) void {
        command_list.vtable.endRenderPass(command_list.ptr);
    }
};
