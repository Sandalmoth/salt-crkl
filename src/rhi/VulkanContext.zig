const std = @import("std");
pub const vk = @import("vulkan");

const rhi = @import("root.zig");

const log = std.log.scoped(.rhi_vulkan);

const Context = @This();

const SlotPool = @import("SlotPool.zig");
const HandlePool = @import("handle_pool.zig").HandlePool;
const OffsetAllocator = @import("OffsetAllocator.zig").Allocator;
const OffsetAllocation = @import("OffsetAllocator.zig").Allocation;

pub const PlatformError = error{Platform};
pub const Platform = struct {
    // TODO not sure what the best function signatures are here
    getInstanceProcAddress: *const fn (?*anyopaque, [*:0]const u8) vk.PfnVoidFunction,
    getRequiredInstanceExtensions: *const fn () PlatformError![]const [*:0]const u8,
    createWindowSurface: *const fn (vk.Instance, window: *anyopaque) PlatformError!vk.SurfaceKHR,
    getFramebufferSize: *const fn (window: *anyopaque) PlatformError!vk.Extent2D,
};

/// enable_validation activates the validation layer
/// enable_debug activates debug_utils and buffer_device_address_capture_replay
pub const Config = struct {
    name: [:0]const u8,
    preferred_physical_device: ?[]const u8 = null,
    tmp_size: usize = 32 * 1024 * 1024,
    upload_staging_size: usize = 256 * 1024 * 1024,
    download_staging_size: usize = 64 * 1024 * 1024,
    max_view_count: u32 = 256 * 1024,
    max_sampler_count: u32 = 1024,
    max_graphics_pipeline_count: u32 = 4 * 1024,
    max_compute_pipeline_count: u32 = 4 * 1024,
    max_shader_count: u32 = 16 * 1024,
    max_swapchain_count: u32 = 1024,
    enable_debug: bool = @import("builtin").mode == .debug,
    enable_validation: bool = @import("builtin").mode == .debug,
};

const PhysicalQueue = struct {
    queue: vk.QueueProxy,
    family: u32,
    semaphore: vk.Semaphore,
    value: u64,
};

const api_version: u32 = @bitCast(vk.API_VERSION_1_3);

const layers = [_][*:0]const u8{};
const debug_layers = [_][*:0]const u8{
    "VK_LAYER_KHRONOS_validation",
};

const instance_extensions = [_][*:0]const u8{
    "VK_KHR_surface",
};
const debug_instance_extensions = [_][*:0]const u8{
    "VK_EXT_debug_utils",
};

const device_extensions = [_][*:0]const u8{
    "VK_KHR_swapchain",
};
const debug_device_extensions = [_][*:0]const u8{};

const device_features = vk.PhysicalDeviceFeatures{
    .multi_draw_indirect = .true,
    .draw_indirect_first_instance = .true,
    .shader_int_64 = .true,
    .texture_compression_bc = .true,
    .depth_bias_clamp = .true,
    .fragment_stores_and_atomics = .true,
};
const device_features_1_1 = vk.PhysicalDeviceVulkan11Features{
    .p_next = @ptrCast(@constCast(&device_features_1_2)),
    .shader_draw_parameters = .true,
};
const device_features_1_2 = vk.PhysicalDeviceVulkan12Features{
    .p_next = @ptrCast(@constCast(&device_features_1_3)),
    .buffer_device_address = .true,
    .buffer_device_address_capture_replay = .true, // FIXME somehow make this depend on the config
    .descriptor_binding_partially_bound = .true,
    .descriptor_binding_sampled_image_update_after_bind = .true,
    .descriptor_binding_storage_image_update_after_bind = .true,
    .descriptor_binding_update_unused_while_pending = .true,
    .descriptor_indexing = .true,
    .draw_indirect_count = .true,
    .runtime_descriptor_array = .true,
    .scalar_block_layout = .true,
    .shader_sampled_image_array_non_uniform_indexing = .true,
    .shader_storage_image_array_non_uniform_indexing = .true,
    .timeline_semaphore = .true,
};
const device_features_1_3 = vk.PhysicalDeviceVulkan13Features{
    .dynamic_rendering = .true,
    .synchronization_2 = .true,
};

const vtable: rhi.Context.VTable = .{
    .createSwapchain = createSwapchain,
    .destroySwapchain = destroySwapchain,
    .acquireSwapchain = acquireSwapchain,
    .createTexture = createTexture,
    .createSampler = undefined,
    .createShader = createShader,
    .createGraphicsPipeline = createGraphicsPipeline,
    .createComputePipeline = undefined,
    .destroyTexture = destroyTexture,
    .destroySampler = undefined,
    .destroyShader = destroyShader,
    .destroyGraphicsPipeline = queueDestroyGraphicsPipeline,
    .destroyComputePipeline = undefined,
    .stagingAllocator = stagingAllocator,
    .invalidate = undefined,
    .alloc = alloc,
    .free = free,
    .acquireCommandList = acquireCommandList,
    .submit = submit,
    .wait = wait,
};

const Image = struct {
    image: vk.Image,
    memory: union(enum) {
        slab: struct {
            allocation: OffsetAllocation,
            slab: *TextureAllocator.Slab,
        },
        dedicated: vk.DeviceMemory,
    },
    size: [3]u32,
    mip_levels: u32,
    format: vk.Format,
    layout: vk.ImageLayout,
    writer: vk.PipelineStageFlags2,
    readers: vk.PipelineStageFlags2,
};

const View = struct {
    view: vk.ImageView,
    image: *Image,
};

const Sampler = struct {};

const Swapchain = struct {
    window: rhi.Window,
    surface: vk.SurfaceKHR,
    swapchain: vk.SwapchainKHR,
    images: []vk.Image,
    views: []vk.ImageView,
    release_semaphores: []vk.Semaphore,
    image_index: ?u32, // null if not acquired
    acquire_semaphore: vk.Semaphore,
    must_recreate: bool,
    size: [2]u32,
};

const Shader = struct {
    module: vk.ShaderModule,
};

const GraphicsPipeline = struct {
    pipeline: vk.Pipeline,
};

const ComputePipeline = struct {};

const CommandPool = struct {
    pool: vk.CommandPool,
    buffer: vk.CommandBuffer,
};

const CommandList = struct {
    const vtable: rhi.CommandList.VTable = .{
        .beginComputePass = undefined,
        .beginRenderPass = beginRenderPass,
        .bindComputePipeline = undefined,
        .bindGraphicsPipeline = bindGraphicsPipeline,
        .blit = undefined,
        .copy = undefined,
        .download = undefined,
        .upload = upload,
        .dispatch = undefined,
        .dispatchIndirect = undefined,
        .drawIndexed = drawIndexed,
        .drawIndexedIndirect = undefined,
        .drawIndexedIndirectCount = undefined,
        .endComputePass = undefined,
        .endRenderPass = endRenderPass,
        .stream = stream,
        .sync = undefined,
        .syncTexture = undefined,
        .present = present,
        .textureCopy = undefined,
        .textureDownload = undefined,
        .textureUpload = undefined,
    };

    const Command = union(enum) {
        upload: struct {
            src: []const u8,
            dst: rhi.DeviceAddress,
        },
        begin_render_pass: struct {
            color_attachments: []const rhi.RenderAttachment,
            depth_attachment: ?rhi.RenderAttachment,
            stencil_attachment: ?rhi.RenderAttachment,
        },
        bind_graphics_pipeline: struct {
            pipeline_handle: rhi.GraphicsPipeline,
            dynamic_state: rhi.DynamicState,
        },
        draw_indexed: struct {
            root_data: rhi.DeviceAddress,
            index_buffer: rhi.DeviceAddress,
            index_count: u32,
            instance_count: u32,
        },
        end_render_pass: void,
        present: struct {
            view_handle: rhi.View,
            swapchain_handle: rhi.Swapchain,
        },
        dummy: void, // so i don't have to keep (un)commenting the else block in submit
    };

    const Slab = struct {
        allocation: StreamingAllocator.Allocation,
        cursor: usize,
    };

    ctx: *Context,
    arena: std.mem.Allocator,
    commands: std.ArrayList(Command) = .empty,
    slabs: std.ArrayList(Slab) = .empty,
    valid: bool = true,

    fn upload(
        ptr: *anyopaque,
        src: []const u8,
        dst: rhi.DeviceAddress,
    ) void {
        const command_list: *CommandList = @ptrCast(@alignCast(ptr));
        if (!command_list.valid) return;
        command_list.commands.append(command_list.arena, .{
            .upload = .{ .src = src, .dst = dst },
        }) catch |e| {
            log.err("CommandList.{s} failed ({}) and is now invalid", .{ @src().fn_name, e });
            command_list.valid = false;
        };
    }

    fn present(
        ptr: *anyopaque,
        view: rhi.View,
        swapchain: rhi.Swapchain,
    ) void {
        const command_list: *CommandList = @ptrCast(@alignCast(ptr));
        if (!command_list.valid) return;
        command_list.commands.append(command_list.arena, .{
            .present = .{ .view_handle = view, .swapchain_handle = swapchain },
        }) catch |e| {
            log.err("CommandList.{s} failed ({}) and is now invalid", .{ @src().fn_name, e });
            command_list.valid = false;
        };
    }

    fn beginRenderPass(
        ptr: *anyopaque,
        color_attachments: []const rhi.RenderAttachment,
        depth_attachment: ?rhi.RenderAttachment,
        stencil_attachment: ?rhi.RenderAttachment,
    ) void {
        const command_list: *CommandList = @ptrCast(@alignCast(ptr));
        if (!command_list.valid) return;
        const color_attachments_copy = command_list.arena.dupe(
            rhi.RenderAttachment,
            color_attachments,
        ) catch |e| {
            log.err("CommandList.{s} failed ({}) and is now invalid", .{ @src().fn_name, e });
            command_list.valid = false;
            return;
        };
        command_list.commands.append(command_list.arena, .{
            .begin_render_pass = .{
                .color_attachments = color_attachments_copy,
                .depth_attachment = depth_attachment,
                .stencil_attachment = stencil_attachment,
            },
        }) catch |e| {
            log.err("CommandList.{s} failed ({}) and is now invalid", .{ @src().fn_name, e });
            command_list.valid = false;
        };
    }

    fn bindGraphicsPipeline(
        ptr: *anyopaque,
        pipeline_handle: rhi.GraphicsPipeline,
        dynamic_state: rhi.DynamicState,
    ) void {
        const command_list: *CommandList = @ptrCast(@alignCast(ptr));
        if (!command_list.valid) return;
        command_list.commands.append(command_list.arena, .{
            .bind_graphics_pipeline = .{
                .pipeline_handle = pipeline_handle,
                .dynamic_state = dynamic_state,
            },
        }) catch |e| {
            log.err("CommandList.{s} failed ({}) and is now invalid", .{ @src().fn_name, e });
            command_list.valid = false;
        };
    }

    fn stream(ptr: *anyopaque, data: []const u8) rhi.CommandList.Error!rhi.DeviceAddress {
        const command_list: *CommandList = @ptrCast(@alignCast(ptr));

        // OPTIMIZE pack the data better to improve cache locality on gpu reads

        var max_slab_size: usize = 512; // half the minimum slab size
        var device_address: u64 = 0;
        for (command_list.slabs.items) |*slab| {
            max_slab_size = @max(max_slab_size, slab.allocation.mapped_memory.len);
            const dst = std.mem.alignForward(usize, slab.cursor, 64);
            if (dst + data.len <= slab.allocation.mapped_memory.len) {
                device_address = slab.allocation.device_address + dst;
                @memcpy(slab.allocation.mapped_memory[dst..], data);
                slab.cursor += data.len;
            }
        }

        if (device_address == 0) {
            max_slab_size = @max(max_slab_size, std.math.ceilPowerOfTwoAssert(usize, data.len));
            try command_list.slabs.ensureUnusedCapacity(command_list.arena, 1);
            var slab: Slab = .{
                .allocation = command_list.ctx.streaming_allocator.allocate(
                    2 * max_slab_size,
                ) catch return error.OutOfMemory,
                .cursor = 0,
            };
            device_address = slab.allocation.device_address;
            slab.cursor += data.len;
            command_list.slabs.appendAssumeCapacity(slab);
        }

        return @fromBackingInt(device_address);
    }

    fn drawIndexed(
        ptr: *anyopaque,
        root_data: rhi.DeviceAddress,
        index_buffer: rhi.DeviceAddress,
        index_count: u32,
        instance_count: u32,
    ) void {
        const command_list: *CommandList = @ptrCast(@alignCast(ptr));
        if (!command_list.valid) return;
        command_list.commands.append(command_list.arena, .{
            .draw_indexed = .{
                .root_data = root_data,
                .index_buffer = index_buffer,
                .index_count = index_count,
                .instance_count = instance_count,
            },
        }) catch |e| {
            log.err("CommandList.{s} failed ({}) and is now invalid", .{ @src().fn_name, e });
            command_list.valid = false;
        };
    }

    fn endRenderPass(
        ptr: *anyopaque,
    ) void {
        const command_list: *CommandList = @ptrCast(@alignCast(ptr));
        if (!command_list.valid) return;
        command_list.commands.append(command_list.arena, .{
            .end_render_pass = {},
        }) catch |e| {
            log.err("CommandList.{s} failed ({}) and is now invalid", .{ @src().fn_name, e });
            command_list.valid = false;
        };
    }
};

gpa: std.mem.Allocator,
io: std.Io,
platform: Platform,
config: Config,

base: vk.BaseWrapper,
instance: vk.InstanceProxy,
device: vk.DeviceProxy,

physical_device: vk.PhysicalDevice,
physical_device_properties: vk.PhysicalDeviceProperties,
physical_device_descriptor_indexing_properties: vk.PhysicalDeviceDescriptorIndexingProperties,
physical_device_memory_properties: vk.PhysicalDeviceMemoryProperties,

graphics_queue: *PhysicalQueue,
present_queue: *PhysicalQueue,
queue_family_indices: []u32,

descriptor_set_layout: vk.DescriptorSetLayout,
pipeline_layout: vk.PipelineLayout,
descriptor_pool: vk.DescriptorPool,
descriptor_set: vk.DescriptorSet,

command_pool_depot: Depot(CommandPool),
acquire_semaphore_depot: Depot(vk.Semaphore),

command_list_pool: std.heap.MemoryPool(CommandList),

deferred_destruction_queue: std.ArrayList(struct {
    object: union(enum) {
        graphics_pipeline_handle: rhi.GraphicsPipeline,
    },
    /// semaphore_value should be the value when the final use is done
    semaphore_value: u64,
}),
deferred_destruction_counter: u32,

buffer_allocator: BufferAllocator,
texture_allocator: TextureAllocator,
upload_allocator: StagingAllocator,
download_allocator: StagingAllocator,
streaming_allocator: StreamingAllocator,

image_pool: std.heap.MemoryPool(Image),
view_pool: HandlePool(rhi.View, View),
sampler_pool: HandlePool(rhi.Sampler, Sampler),
graphics_pipeline_pool: HandlePool(rhi.GraphicsPipeline, GraphicsPipeline),
compute_pipeline_pool: HandlePool(rhi.ComputePipeline, ComputePipeline),
shader_pool: HandlePool(rhi.Shader, Shader),
swapchain_pool: HandlePool(rhi.Swapchain, Swapchain),

writer: vk.PipelineStageFlags2,
readers: vk.PipelineStageFlags2,

pub fn init(
    gpa: std.mem.Allocator,
    io: std.Io,
    platform: Context.Platform,
    config: Context.Config,
    window: rhi.Window,
) !rhi.Context {
    var arena_impl: std.heap.ArenaAllocator = .init(gpa);
    defer arena_impl.deinit();
    const arena = arena_impl.allocator();

    const ctx = try gpa.create(Context);
    errdefer gpa.destroy(ctx);

    ctx.gpa = gpa;
    ctx.io = io;
    ctx.platform = platform;
    ctx.config = config;
    ctx.base = .load(platform.getInstanceProcAddress);

    try ctx.initInstance(arena, platform, config);
    errdefer ctx.deinitInstance();
    try ctx.initDevice(arena, config, window);
    errdefer ctx.deinitDevice();
    try ctx.initPipelineLayout();
    errdefer ctx.deinitPipelineLayout();

    ctx.command_pool_depot = .init(gpa);
    ctx.acquire_semaphore_depot = .init(gpa);

    ctx.command_list_pool = .empty;

    ctx.deferred_destruction_queue = .empty;
    ctx.deferred_destruction_counter = 0;

    ctx.buffer_allocator = try .init(ctx);
    errdefer ctx.buffer_allocator.deinit();
    ctx.texture_allocator = try .init(ctx);
    errdefer ctx.texture_allocator.deinit();
    ctx.upload_allocator = try .init(ctx, .upload);
    errdefer ctx.upload_allocator.deinit();
    ctx.download_allocator = try .init(ctx, .download);
    errdefer ctx.download_allocator.deinit();
    ctx.streaming_allocator = try .init(ctx);
    errdefer ctx.streaming_allocator.deinit();

    ctx.swapchain_pool = try .init(ctx.gpa, config.max_swapchain_count);
    errdefer ctx.swapchain_pool.deinit(ctx.gpa);
    ctx.shader_pool = try .init(ctx.gpa, config.max_shader_count);
    errdefer ctx.shader_pool.deinit(ctx.gpa);
    ctx.graphics_pipeline_pool = try .init(ctx.gpa, config.max_graphics_pipeline_count);
    errdefer ctx.graphics_pipeline_pool.deinit(ctx.gpa);
    ctx.view_pool = try .init(ctx.gpa, config.max_view_count);
    errdefer ctx.view_pool.deinit(ctx.gpa);
    ctx.image_pool = .empty;

    ctx.writer = .{};
    ctx.readers = .{};

    return .{
        .ptr = ctx,
        .vtable = &Context.vtable,
    };
}

pub fn deinit(rhi_ctx: rhi.Context) void {
    // TODO think about best way of handling errors during cleanup
    // i think just leaking is the most sensible

    const ctx: *Context = @ptrCast(@alignCast(rhi_ctx.ptr));

    ctx.device.deviceWaitIdle() catch |e| {
        log.warn("Failed deviceWaitIdle in deinit: {}", .{e});
        return; // leak memory and vulkan resources and let the OS deal with it
    };

    for (ctx.command_pool_depot.data.items) |item| {
        ctx.device.freeCommandBuffers(item.data.pool, &.{item.data.buffer});
        ctx.device.destroyCommandPool(item.data.pool, null);
    }
    ctx.command_pool_depot.deinit();
    for (ctx.acquire_semaphore_depot.data.items) |item| {
        ctx.device.destroySemaphore(item.data, null);
    }
    ctx.acquire_semaphore_depot.deinit();

    // NOTE deviceWaitIdle guarantees nothing is in use
    ctx.texture_allocator.sweep(std.math.maxInt(u64));
    ctx.sweep(std.math.maxInt(u64));

    ctx.image_pool.deinit(ctx.gpa);
    ctx.view_pool.deinit(ctx.gpa);
    ctx.swapchain_pool.deinit(ctx.gpa);
    ctx.shader_pool.deinit(ctx.gpa);
    ctx.graphics_pipeline_pool.deinit(ctx.gpa);

    ctx.streaming_allocator.deinit();
    ctx.download_allocator.deinit();
    ctx.upload_allocator.deinit();
    ctx.texture_allocator.deinit();
    ctx.buffer_allocator.deinit();

    std.debug.assert(ctx.deferred_destruction_queue.items.len == 0);
    ctx.deferred_destruction_queue.deinit(ctx.gpa);

    ctx.command_list_pool.deinit(ctx.gpa);

    ctx.deinitPipelineLayout();
    ctx.deinitDevice();
    ctx.deinitInstance();

    ctx.gpa.destroy(ctx);
}

fn createSwapchain(
    ptr: *anyopaque,
    create_info: rhi.SwapchainCreateInfo,
) rhi.Context.Error!rhi.Swapchain {
    const ctx: *Context = @ptrCast(@alignCast(ptr));
    const swapchain_handle = try ctx.swapchain_pool.acquire();
    errdefer ctx.swapchain_pool.release(swapchain_handle);
    const swapchain = ctx.swapchain_pool.get(swapchain_handle);

    const surface = try ctx.platform.createWindowSurface(ctx.instance.handle, create_info.window);
    errdefer ctx.instance.destroySurfaceKHR(surface, null);

    swapchain.* = Swapchain{
        .surface = surface,
        .window = create_info.window,
        .swapchain = .null,
        .images = &.{},
        .views = &.{},
        .release_semaphores = &.{},
        .image_index = null,
        .acquire_semaphore = .null,
        .must_recreate = true,
        .size = undefined,
    };

    return swapchain_handle;
}

fn destroySwapchain(ptr: *anyopaque, swapchain_handle: rhi.Swapchain) void {
    const ctx: *Context = @ptrCast(@alignCast(ptr));
    const swapchain = ctx.swapchain_pool.get(swapchain_handle);

    // needs idle to make sure it's not in use since we can't wait on present
    ctx.device.deviceWaitIdle() catch |e| {
        log.warn("Failed deviceWaitIdle in destroySwapchain: {}", .{e});
        return; // cleanup will be difficult in this case, just leak the memory for now (FIXME?)
    };

    if (swapchain.swapchain != .null) {
        for (0..swapchain.images.len) |i| {
            ctx.device.destroySemaphore(swapchain.release_semaphores[i], null);
            ctx.device.destroyImageView(swapchain.views[i], null);
        }
        ctx.device.destroySwapchainKHR(swapchain.swapchain, null);
        ctx.gpa.free(swapchain.release_semaphores);
        ctx.gpa.free(swapchain.views);
        ctx.gpa.free(swapchain.images);
    }

    ctx.instance.destroySurfaceKHR(swapchain.surface, null);

    ctx.swapchain_pool.release(swapchain_handle);
}

fn acquireSwapchain(
    ptr: *anyopaque,
    swapchain_handle: rhi.Swapchain,
    timeout: u64,
) rhi.Context.Error!?[2]u32 {
    const ctx: *Context = @ptrCast(@alignCast(ptr));
    const swapchain = ctx.swapchain_pool.get(swapchain_handle);

    std.debug.assert(swapchain.image_index == null);

    const framebuffer_size = try ctx.platform.getFramebufferSize(swapchain.window);
    if (swapchain.must_recreate or swapchain.swapchain == .null or
        swapchain.size[0] != framebuffer_size.width or
        swapchain.size[1] != framebuffer_size.height)
    {
        ctx.recreateSwapchain(swapchain) catch |e| {
            if (e == error.Minimized) return null;
            return asContextError(e);
        };
    }

    const acquire_semaphore = ctx.acquire_semaphore_depot.pop(
        ctx.device.getSemaphoreCounterValue(ctx.graphics_queue.semaphore) catch |e| {
            return asContextError(e);
        },
    ) orelse blk: {
        try ctx.acquire_semaphore_depot.addCapacity();
        break :blk ctx.device.createSemaphore(&.{}, null) catch return null;
    };
    // NOTE the acquire semaphore is returned to the depot if we fail to acquire

    const result = ctx.device.acquireNextImageKHR(
        swapchain.swapchain,
        timeout,
        acquire_semaphore,
        .null,
    ) catch |e| switch (e) {
        error.OutOfDateKHR => vk.DeviceWrapper.AcquireNextImageKHRResult{
            .result = .error_out_of_date_khr,
            .image_index = undefined,
        },
        else => {
            ctx.acquire_semaphore_depot.pushAssumeCapacity(acquire_semaphore, 0);
            return asContextError(e);
        },
    };
    switch (result.result) {
        .suboptimal_khr, .error_out_of_date_khr => swapchain.must_recreate = true,
        else => {},
    }
    switch (result.result) {
        .success, .suboptimal_khr => {
            swapchain.image_index = result.image_index;
            swapchain.acquire_semaphore = acquire_semaphore;
        },
        .timeout, .not_ready, .error_out_of_date_khr => {
            ctx.acquire_semaphore_depot.pushAssumeCapacity(acquire_semaphore, 0);
        },
        else => unreachable,
    }

    if (swapchain.image_index != null) {
        return swapchain.size;
    } else {
        return null;
    }
}

fn recreateSwapchain(ctx: *Context, swapchain: *Swapchain) !void {
    try ctx.device.deviceWaitIdle();

    var arena_impl = std.heap.ArenaAllocator.init(ctx.gpa);
    defer _ = arena_impl.deinit();
    const arena = arena_impl.allocator();

    const capabilities = try ctx.instance.getPhysicalDeviceSurfaceCapabilitiesKHR(
        ctx.physical_device,
        swapchain.surface,
    );
    const formats = try ctx.instance.getPhysicalDeviceSurfaceFormatsAllocKHR(
        ctx.physical_device,
        swapchain.surface,
        arena,
    );
    const present_modes = try ctx.instance.getPhysicalDeviceSurfacePresentModesAllocKHR(
        ctx.physical_device,
        swapchain.surface,
        arena,
    );

    log.debug("(re)creating swapchain", .{});
    const format = pickSwapchainFormat(.sdr, formats) orelse formats[0];
    log.debug("- format:       {} {}", .{ format.format, format.color_space });
    const present_mode = pickSwapchainPresentMode(.fifo, present_modes) orelse .fifo_khr;
    log.debug("- present_mode: {}", .{present_mode});
    const extent = try getSwapchainExtent(ctx.platform, capabilities, swapchain.window);
    log.debug("- extent:       {}", .{extent});
    const count = getSwapchainImageCount(capabilities);
    log.debug("- image count:  {}", .{count});

    swapchain.size = .{ extent.width, extent.height };
    const old_swapchain = swapchain.swapchain;

    var create_info = vk.SwapchainCreateInfoKHR{
        .surface = swapchain.surface,
        .min_image_count = count,
        .image_format = format.format,
        .image_color_space = format.color_space,
        .image_extent = extent,
        .image_array_layers = 1,
        .image_usage = .{
            .color_attachment = true,
            .transfer_dst = capabilities.supported_usage_flags.transfer_dst,
        },
        .image_sharing_mode = if (ctx.queue_family_indices.len == 1) .exclusive else .concurrent,
        .p_queue_family_indices = @ptrCast(ctx.queue_family_indices),
        .queue_family_index_count = @intCast(ctx.queue_family_indices.len),
        .pre_transform = capabilities.current_transform,
        .composite_alpha = .{ .opaque_khr = true },
        .present_mode = present_mode,
        .clipped = .true,
        .old_swapchain = old_swapchain,
    };
    swapchain.swapchain = try ctx.device.createSwapchainKHR(
        &create_info,
        null,
    );
    errdefer ctx.device.destroySwapchainKHR(swapchain.swapchain, null);

    if (old_swapchain != .null) {
        for (0..swapchain.images.len) |i| {
            ctx.device.destroySemaphore(swapchain.release_semaphores[i], null);
            ctx.device.destroyImageView(swapchain.views[i], null);
        }
        ctx.device.destroySwapchainKHR(old_swapchain, null);
        ctx.gpa.free(swapchain.release_semaphores);
        ctx.gpa.free(swapchain.views);
        ctx.gpa.free(swapchain.images);
    }

    swapchain.images = try ctx.device.getSwapchainImagesAllocKHR(
        swapchain.swapchain,
        ctx.gpa,
    );
    errdefer ctx.gpa.free(swapchain.images);
    std.debug.assert(swapchain.images.len == count);

    swapchain.views = try ctx.gpa.alloc(vk.ImageView, count);
    errdefer ctx.gpa.free(swapchain.views);
    for (swapchain.images, 0..) |image, i| {
        const view_create_info = vk.ImageViewCreateInfo{
            .image = image,
            .view_type = .@"2d",
            .format = format.format,
            .components = .{ .r = .identity, .g = .identity, .b = .identity, .a = .identity },
            .subresource_range = .{
                .aspect_mask = .{ .color = true },
                .base_mip_level = 0,
                .level_count = 1,
                .base_array_layer = 0,
                .layer_count = 1,
            },
        };
        swapchain.views[i] = ctx.device.createImageView(&view_create_info, null) catch |e| {
            // cleanup pattern
            var j = i;
            while (j > 0) : (j -= 1) ctx.device.destroyImageView(swapchain.views[j - 1], null);
            return e;
        };
    }

    swapchain.release_semaphores = try ctx.gpa.alloc(vk.Semaphore, count);
    errdefer ctx.gpa.free(swapchain.release_semaphores);
    for (0..count) |i| {
        swapchain.release_semaphores[i] = ctx.device.createSemaphore(&.{}, null) catch |e| {
            var j = i;
            while (j > 0) : (j -= 1) ctx.device.destroySemaphore(swapchain.release_semaphores[j - 1], null);
            return e;
        };
    }

    swapchain.must_recreate = false;

    // TODO recreate the graphics pipeline (if null or the format is changed)
}

fn pickSwapchainFormat(
    swapchain_composition: rhi.Composition,
    available_formats: []vk.SurfaceFormatKHR,
) ?vk.SurfaceFormatKHR {
    std.debug.assert(available_formats.len > 0);

    const requested_formats: []const vk.SurfaceFormatKHR = switch (swapchain_composition) {
        .sdr => &.{
            .{ .format = .b8g8r8a8_srgb, .color_space = .srgb_nonlinear_khr },
            .{ .format = .r8g8b8a8_srgb, .color_space = .srgb_nonlinear_khr },
        },
    };

    for (requested_formats) |req| {
        for (available_formats) |ava| {
            if (std.meta.eql(req, ava)) return req;
        }
    }

    log.warn("None of the requested swapchain surface formats were found", .{});
    return null;
}

fn pickSwapchainPresentMode(
    present_mode: rhi.PresentMode,
    available_modes: []vk.PresentModeKHR,
) ?vk.PresentModeKHR {
    const requested_mode: vk.PresentModeKHR = switch (present_mode) {
        .fifo => .fifo_khr,
        .mailbox => .mailbox_khr,
    };

    for (available_modes) |ava| {
        if (requested_mode == ava) return requested_mode;
    }
    return null;
}

fn getSwapchainExtent(
    platform: Platform,
    capabilities: vk.SurfaceCapabilitiesKHR,
    window: rhi.Window,
) !vk.Extent2D {
    if (capabilities.current_extent.width != 0xFFFFFFFF and
        capabilities.current_extent.height != 0xFFFFFFFF)
    {
        return capabilities.current_extent;
    }
    var extent = try platform.getFramebufferSize(window);
    if (extent.width == 0 and extent.height == 0) return error.Minimized;
    extent.width = std.math.clamp(
        extent.width,
        capabilities.min_image_extent.width,
        capabilities.max_image_extent.width,
    );
    extent.height = std.math.clamp(
        extent.height,
        capabilities.min_image_extent.height,
        capabilities.max_image_extent.height,
    );
    return extent;
}

fn getSwapchainImageCount(capabilities: vk.SurfaceCapabilitiesKHR) u32 {
    var count = @max(capabilities.min_image_count, 2); // avoid having any extras, minimize delays
    if (capabilities.max_image_count > 0) count = @min(count, capabilities.max_image_count);
    return count;
}

fn createShader(
    ptr: *anyopaque,
    create_info: rhi.ShaderCreateInfo,
) rhi.Context.Error!rhi.Shader {
    const ctx: *Context = @ptrCast(@alignCast(ptr));
    std.debug.assert(@intFromPtr(create_info.src.ptr) % 4 == 0); // SPIR-V alignment requirement
    const shader_handle = try ctx.shader_pool.acquire();
    errdefer ctx.shader_pool.release(shader_handle);
    const shader = ctx.shader_pool.get(shader_handle);
    shader.* = .{
        .module = ctx.device.createShaderModule(&.{
            .code_size = @sizeOf(u32) * create_info.src.len,
            .p_code = @ptrCast(@alignCast(create_info.src.ptr)),
        }, null) catch |e| return asContextError(e),
    };
    return shader_handle;
}

fn destroyShader(
    ptr: *anyopaque,
    shader_handle: rhi.Shader,
) void {
    const ctx: *Context = @ptrCast(@alignCast(ptr));
    const shader = ctx.shader_pool.get(shader_handle);
    ctx.device.destroyShaderModule(shader.module, null);
    ctx.shader_pool.release(shader_handle);
}

fn createGraphicsPipeline(
    ptr: *anyopaque,
    create_info: rhi.GraphicsPipelineCreateInfo,
) rhi.Context.Error!rhi.GraphicsPipeline {
    const ctx: *Context = @ptrCast(@alignCast(ptr));
    const pipeline_handle = try ctx.graphics_pipeline_pool.acquire();
    errdefer ctx.graphics_pipeline_pool.release(pipeline_handle);
    const pipeline = ctx.graphics_pipeline_pool.get(pipeline_handle);

    // TODO handle fragment-shader-free pipelines
    std.debug.assert(create_info.fragment_shader != null);

    const vertex_shader = ctx.shader_pool.get(create_info.vertex_shader);
    const fragment_shader = ctx.shader_pool.get(create_info.fragment_shader.?);
    const shader_stages = [_]vk.PipelineShaderStageCreateInfo{ .{
        .stage = .{ .vertex = true },
        .module = vertex_shader.module,
        .p_name = "main",
    }, .{
        .stage = .{ .fragment = true },
        .module = fragment_shader.module,
        .p_name = "main",
    } };

    const dynamic_states = [_]vk.DynamicState{
        .viewport,
        .scissor,
        .depth_bias,
        .blend_constants,
        .stencil_compare_mask,
        .stencil_write_mask,
        .stencil_reference,
        .cull_mode,
        .front_face,
        .primitive_topology,
        .depth_test_enable,
        .depth_write_enable,
        .depth_compare_op,
        .depth_bounds_test_enable,
        .stencil_test_enable,
        .stencil_op,
        .depth_bias_enable,
        .primitive_restart_enable,
    };

    var arena_impl: std.heap.ArenaAllocator = .init(ctx.gpa);
    defer arena_impl.deinit();
    const arena = arena_impl.allocator();

    const color_attachment_formats = try arena.alloc(
        vk.Format,
        create_info.color_attachments.len,
    );
    const color_blend_attachments = try arena.alloc(
        vk.PipelineColorBlendAttachmentState,
        create_info.color_attachments.len,
    );
    for (create_info.color_attachments, 0..) |color_attachment, i| {
        color_attachment_formats[i] = vulkanFormat(color_attachment.format);
        var cba = std.mem.zeroes(vk.PipelineColorBlendAttachmentState);
        cba.color_write_mask = vulkanColorWriteMask(color_attachment.color_write_mask);
        if (color_attachment.blend_state) |blend_state| {
            cba.blend_enable = .true;
            cba.src_color_blend_factor = vulkanBlendFactor(blend_state.src_color_blend_factor);
            cba.dst_color_blend_factor = vulkanBlendFactor(blend_state.dst_color_blend_factor);
            cba.color_blend_op = vulkanBlendOp(blend_state.color_blend_op);
            cba.src_alpha_blend_factor = vulkanBlendFactor(blend_state.src_alpha_blend_factor);
            cba.dst_alpha_blend_factor = vulkanBlendFactor(blend_state.dst_alpha_blend_factor);
            cba.alpha_blend_op = vulkanBlendOp(blend_state.alpha_blend_op);
        }
        color_blend_attachments[i] = cba;
    }

    const dynamic_rendering: vk.PipelineRenderingCreateInfo = .{
        .color_attachment_count = @intCast(color_attachment_formats.len),
        .p_color_attachment_formats = if (color_attachment_formats.len > 0) @ptrCast(&color_attachment_formats[0]) else null,
        .depth_attachment_format = if (create_info.depth_attachment_format) |format| vulkanFormat(format) else .undefined,
        .stencil_attachment_format = if (create_info.stencil_attachment_format) |format| vulkanFormat(format) else .undefined,
        .view_mask = 0, // multiview is not supported
    };

    const pipeline_create_info: vk.GraphicsPipelineCreateInfo = .{
        .stage_count = @intCast(shader_stages.len),
        .p_stages = @ptrCast(&shader_stages[0]),
        .p_vertex_input_state = &.{}, // not supported
        .p_input_assembly_state = &.{
            .topology = .triangle_list,
            .primitive_restart_enable = .false,
        },
        .p_viewport_state = &.{
            .viewport_count = 1, // multiple viewports are not supported
            .scissor_count = 1, // multiple viewports are not supported
        },
        .p_rasterization_state = &.{
            .depth_clamp_enable = .false, // depth clamp not supported
            .rasterizer_discard_enable = .false,
            .polygon_mode = vulkanPolygonMode(create_info.polygon_mode),
            .line_width = 1.0,
            .cull_mode = .{ .back = true },
            .front_face = .counter_clockwise,
            .depth_bias_enable = .false,
            .depth_bias_constant_factor = 0.0,
            .depth_bias_clamp = 0.0,
            .depth_bias_slope_factor = 0.0,
        },
        .p_multisample_state = &.{
            .rasterization_samples = vulkanSampleCount(create_info.multisample.sample_count),
            .sample_shading_enable = .false, // sample shading not supported
            .min_sample_shading = 1.0, // sample shading not supported
            .p_sample_mask = null, // sample mask not supported
            .alpha_to_coverage_enable = if (create_info.multisample.enable_alpha_to_coverage) .true else .false,
            .alpha_to_one_enable = .false, // alpha to one not supported
        },
        .p_depth_stencil_state = &.{
            .depth_test_enable = .false,
            .depth_write_enable = .false,
            .depth_compare_op = .never,
            .depth_bounds_test_enable = .false, // depth boudns not supported
            .stencil_test_enable = .false,
            .front = std.mem.zeroes(vk.StencilOpState),
            .back = std.mem.zeroes(vk.StencilOpState),
            .min_depth_bounds = 0.0, // depth boudns not supported
            .max_depth_bounds = 0.0, // depth boudns not supported
        },
        .p_color_blend_state = &.{
            .logic_op_enable = .false, // logic op is not supported
            .logic_op = .clear, // logic op is not supported
            .attachment_count = @intCast(color_blend_attachments.len),
            .p_attachments = if (color_blend_attachments.len > 0) @ptrCast(&color_blend_attachments[0]) else null,
            .blend_constants = @splat(1.0),
        },
        .p_dynamic_state = &.{
            .dynamic_state_count = @intCast(dynamic_states.len),
            .p_dynamic_states = &dynamic_states,
        },
        .layout = ctx.pipeline_layout,
        .render_pass = .null, // dynamic rendering
        .subpass = 0,
        .base_pipeline_handle = .null,
        .base_pipeline_index = -1,
        .p_next = &dynamic_rendering,
    };

    var pipelines: [1]vk.Pipeline = undefined;
    _ = ctx.device.createGraphicsPipelines(
        .null,
        &.{pipeline_create_info},
        null,
        &pipelines,
    ) catch |e| return asContextError(e);

    pipeline.* = .{
        .pipeline = pipelines[0],
    };

    ctx.deferred_destruction_counter += 1;
    try ctx.deferred_destruction_queue.ensureUnusedCapacity(
        ctx.gpa,
        ctx.deferred_destruction_counter,
    );

    return pipeline_handle;
}

fn queueDestroyGraphicsPipeline(ptr: *anyopaque, pipeline_handle: rhi.GraphicsPipeline) void {
    const ctx: *Context = @ptrCast(@alignCast(ptr));
    ctx.deferred_destruction_queue.appendAssumeCapacity(.{
        .object = .{ .graphics_pipeline_handle = pipeline_handle },
        .semaphore_value = ctx.graphics_queue.value,
    });
    ctx.deferred_destruction_counter -= 1;
}

fn stagingAllocator(ptr: *anyopaque, usage: rhi.StagingAllocatorUsage) std.mem.Allocator {
    const ctx: *Context = @ptrCast(@alignCast(ptr));
    return .{
        .ptr = switch (usage) {
            .upload => &ctx.upload_allocator,
            .download => &ctx.download_allocator,
        },
        .vtable = &.{
            .alloc = StagingAllocator.alloc,
            .resize = StagingAllocator.resize,
            .remap = StagingAllocator.remap,
            .free = StagingAllocator.free,
        },
    };
}

fn createTexture(
    ptr: *anyopaque,
    create_info: rhi.TextureCreateInfo,
    out_views: []rhi.View,
) rhi.Context.Error!rhi.Texture {
    const ctx: *Context = @ptrCast(@alignCast(ptr));
    return ctx.texture_allocator.create(create_info, out_views) catch |e| return asContextError(e);
}

fn destroyTexture(ptr: *anyopaque, texture_handle: rhi.Texture) void {
    const ctx: *Context = @ptrCast(@alignCast(ptr));
    ctx.texture_allocator.queueDestroy(texture_handle, ctx.graphics_queue.value);
}

fn alloc(ptr: *anyopaque, size: u64, alignment: u64) rhi.Context.Error!rhi.DeviceAddress {
    const ctx: *Context = @ptrCast(@alignCast(ptr));
    std.debug.assert(alignment <= 64); // TODO
    const addr = ctx.buffer_allocator.alloc(
        size,
        ctx.device.getSemaphoreCounterValue(ctx.graphics_queue.semaphore) catch |e| {
            return asContextError(e);
        },
    ) catch |e| return asContextError(e);
    return @fromBackingInt(addr);
}

fn free(ptr: *anyopaque, addr: rhi.DeviceAddress) void {
    const ctx: *Context = @ptrCast(@alignCast(ptr));
    ctx.buffer_allocator.queueFree(
        @backingInt(addr),
        ctx.graphics_queue.value,
    );
}

fn acquireCommandList(
    ptr: *anyopaque,
    arena: std.mem.Allocator,
) rhi.Context.Error!rhi.CommandList {
    const ctx: *Context = @ptrCast(@alignCast(ptr));
    const command_list = try ctx.command_list_pool.create(ctx.gpa);
    command_list.* = .{
        .ctx = ctx,
        .arena = arena,
    };
    return .{
        .ptr = command_list,
        .vtable = &CommandList.vtable,
    };
}

fn submit(
    ptr: *anyopaque,
    rhi_command_lists: []const rhi.CommandList,
) rhi.Context.Error!rhi.Fence {
    const ctx: *Context = @ptrCast(@alignCast(ptr));

    var arena_impl: std.heap.ArenaAllocator = .init(ctx.gpa);
    defer arena_impl.deinit();
    const arena = arena_impl.allocator();

    const command_pool = ctx.getCommandPool(
        ctx.device.getSemaphoreCounterValue(ctx.graphics_queue.semaphore) catch |e|
            return asContextError(e),
    ) catch |e| return asContextError(e);
    errdefer ctx.command_pool_depot.pushAssumeCapacity(
        command_pool,
        ctx.graphics_queue.value,
    );
    const command_buffer = command_pool.buffer;
    ctx.device.beginCommandBuffer(
        command_buffer,
        &.{ .flags = .{ .one_time_submit = true } },
    ) catch |e| return asContextError(e);
    ctx.device.cmdBindDescriptorSets(
        command_buffer,
        .graphics,
        ctx.pipeline_layout,
        0,
        &.{ctx.descriptor_set},
        null,
    );
    ctx.device.cmdBindDescriptorSets(
        command_buffer,
        .compute,
        ctx.pipeline_layout,
        0,
        &.{ctx.descriptor_set},
        null,
    );

    var presents: std.ArrayList(struct {
        view_handle: rhi.View,
        swapchain_handle: rhi.Swapchain,
    }) = .empty;

    for (rhi_command_lists) |rhi_command_list| {
        const command_list: *CommandList = @ptrCast(@alignCast(rhi_command_list.ptr));
        for (command_list.commands.items) |command_union| {
            switch (command_union) {
                .upload => |command| {
                    const src = ctx.upload_allocator.buffer;
                    const src_offset = @intFromPtr(command.src.ptr) -
                        @intFromPtr(ctx.upload_allocator.mapped_memory.ptr);
                    const dst = ctx.buffer_allocator.bufferOffset(@backingInt(command.dst));
                    ctx.device.cmdCopyBuffer(command_buffer, src, dst.buffer, &.{.{
                        .src_offset = src_offset,
                        .dst_offset = dst.offset,
                        .size = command.src.len,
                    }});
                },
                .present => |command| {
                    const swapchain = ctx.swapchain_pool.get(command.swapchain_handle);
                    std.debug.assert(swapchain.image_index != null);
                    try presents.append(arena, .{
                        .swapchain_handle = command.swapchain_handle,
                        .view_handle = command.view_handle,
                    });
                },
                .begin_render_pass => |command| {
                    var image_memory_barriers: std.ArrayList(vk.ImageMemoryBarrier2) = .empty;

                    const color_attachment_infos: []vk.RenderingAttachmentInfo =
                        if (command.color_attachments.len > 0)
                            try arena.alloc(vk.RenderingAttachmentInfo, command.color_attachments.len)
                        else
                            &.{};
                    const depth_attachment_info: ?*vk.RenderingAttachmentInfo =
                        if (command.depth_attachment != null)
                            try arena.create(vk.RenderingAttachmentInfo)
                        else
                            null;
                    const stencil_attachment_info: ?*vk.RenderingAttachmentInfo =
                        if (command.stencil_attachment != null)
                            try arena.create(vk.RenderingAttachmentInfo)
                        else
                            null;

                    var render_area_width: ?u32 = null;
                    var render_area_height: ?u32 = null;

                    for (command.color_attachments, 0..) |attachment, i| {
                        const view = ctx.view_pool.get(attachment.view);
                        const image = view.image;

                        // also checks that all attachments are the same size
                        if (render_area_width == null) {
                            render_area_width = image.size[0];
                        } else {
                            std.debug.assert(render_area_width == image.size[0]);
                        }
                        if (render_area_height == null) {
                            render_area_height = image.size[1];
                        } else {
                            std.debug.assert(render_area_height == image.size[1]);
                        }

                        if (image.layout != .attachment_optimal) {
                            try image_memory_barriers.append(arena, .{
                                // TODO narrow src
                                .src_stage_mask = .{ .all_commands = true },
                                .src_access_mask = .{
                                    .memory_read = true,
                                    .memory_write = true,
                                },
                                .dst_stage_mask = .{ .color_attachment_output = true },
                                .dst_access_mask = .{
                                    .color_attachment_read = true,
                                    .color_attachment_write = true,
                                },
                                .old_layout = switch (attachment.load_op) {
                                    .load => image.layout,
                                    .clear, .dont_care => .undefined,
                                },
                                .new_layout = .attachment_optimal,
                                .src_queue_family_index = ctx.graphics_queue.family,
                                .dst_queue_family_index = ctx.graphics_queue.family,
                                .image = image.image,
                                .subresource_range = .{
                                    .aspect_mask = .{ .color = true },
                                    .base_mip_level = 0,
                                    .level_count = image.mip_levels,
                                    .base_array_layer = 0,
                                    .layer_count = image.size[2],
                                },
                            });
                            // TODO if we fail during submit, the tracking info will be damaged
                            // how can we prevent this?
                            image.layout = .attachment_optimal;
                            image.writer = .{ .color_attachment_output = true };
                            image.readers = .{};
                        }

                        color_attachment_infos[i] = .{
                            .image_view = view.view,
                            .image_layout = .attachment_optimal,
                            .resolve_mode = .{},
                            .resolve_image_layout = .undefined,
                            .load_op = vulkanLoadOp(attachment.load_op),
                            .store_op = vulkanStoreOp(attachment.store_op),
                            .clear_value = if (attachment.clear_value) |clear_value|
                                vulkanClearValue(clear_value)
                            else
                                undefined,
                        };
                    }
                    if (command.depth_attachment) |attachment| {
                        // TODO
                        _ = attachment;
                    }
                    if (command.stencil_attachment) |attachment| {
                        // TODO
                        _ = attachment;
                    }

                    // for now don't allow attachment-less rendering
                    std.debug.assert(render_area_width != null and render_area_height != null);

                    ctx.device.cmdPipelineBarrier2(
                        command_buffer,
                        &.{
                            .image_memory_barrier_count = @intCast(image_memory_barriers.items.len),
                            .p_image_memory_barriers = image_memory_barriers.items.ptr,
                        },
                    );

                    ctx.device.cmdBeginRendering(command_buffer, &.{
                        .render_area = .{ .offset = .{ .x = 0, .y = 0 }, .extent = .{
                            .width = render_area_width.?,
                            .height = render_area_height.?,
                        } },
                        .layer_count = 1,
                        .view_mask = 0,
                        .color_attachment_count = @intCast(color_attachment_infos.len),
                        .p_color_attachments = color_attachment_infos.ptr,
                        .p_depth_attachment = depth_attachment_info,
                        .p_stencil_attachment = stencil_attachment_info,
                    });
                },
                .end_render_pass => {
                    ctx.device.cmdEndRendering(command_buffer);
                },
                .bind_graphics_pipeline => |command| {
                    // set all the dynamic state
                    // TODO we should probably store the state in the command buffer and
                    // only update the diff
                    const dynamic_state = command.dynamic_state;
                    const pipeline = ctx.graphics_pipeline_pool.get(command.pipeline_handle);
                    ctx.device.cmdSetViewport(command_buffer, 0, &.{vulkanViewport(dynamic_state.viewport)});
                    ctx.device.cmdSetScissor(command_buffer, 0, &.{vulkanScissor(dynamic_state.scissor)});
                    ctx.device.cmdSetPrimitiveTopology(
                        command_buffer,
                        vulkanPrimitiveTopology(dynamic_state.input_assembly.primitive_topology),
                    );
                    ctx.device.cmdSetPrimitiveRestartEnable(
                        command_buffer,
                        if (dynamic_state.input_assembly.enable_primitive_restart) .true else .false,
                    );
                    ctx.device.cmdSetCullMode(
                        command_buffer,
                        vulkanCullMode(dynamic_state.rasterization.cull_mode),
                    );
                    ctx.device.cmdSetFrontFace(
                        command_buffer,
                        vulkanFrontFace(dynamic_state.rasterization.front_face),
                    );
                    if (dynamic_state.rasterization.depth_bias) |depth_bias| {
                        ctx.device.cmdSetDepthBiasEnable(command_buffer, .true);
                        ctx.device.cmdSetDepthBias(
                            command_buffer,
                            depth_bias.constant_factor,
                            depth_bias.clamp,
                            depth_bias.slope_factor,
                        );
                    } else {
                        ctx.device.cmdSetDepthBiasEnable(command_buffer, .false);
                    }
                    if (dynamic_state.depth_stencil.depth_test) |compare_op| {
                        ctx.device.cmdSetDepthTestEnable(command_buffer, .true);
                        ctx.device.cmdSetDepthCompareOp(command_buffer, vulkanCompareOp(compare_op));
                    } else {
                        ctx.device.cmdSetDepthTestEnable(command_buffer, .false);
                    }
                    ctx.device.cmdSetDepthWriteEnable(
                        command_buffer,
                        if (dynamic_state.depth_stencil.enable_depth_write) .true else .false,
                    );
                    if (dynamic_state.depth_stencil.stencil_test) |stencil_test| {
                        ctx.device.cmdSetStencilTestEnable(command_buffer, .true);
                        const front_op_state = vulkanStencilOpState(stencil_test.front);
                        const back_op_state = vulkanStencilOpState(stencil_test.back);
                        ctx.device.cmdSetStencilOp(
                            command_buffer,
                            .{ .front = true },
                            front_op_state.fail_op,
                            front_op_state.pass_op,
                            front_op_state.depth_fail_op,
                            front_op_state.compare_op,
                        );
                        ctx.device.cmdSetStencilCompareMask(
                            command_buffer,
                            .{ .front = true },
                            front_op_state.compare_mask,
                        );
                        ctx.device.cmdSetStencilWriteMask(
                            command_buffer,
                            .{ .front = true },
                            front_op_state.write_mask,
                        );
                        ctx.device.cmdSetStencilReference(
                            command_buffer,
                            .{ .front = true },
                            front_op_state.reference,
                        );
                        ctx.device.cmdSetStencilOp(
                            command_buffer,
                            .{ .back = true },
                            back_op_state.fail_op,
                            back_op_state.pass_op,
                            back_op_state.depth_fail_op,
                            back_op_state.compare_op,
                        );
                        ctx.device.cmdSetStencilCompareMask(
                            command_buffer,
                            .{ .back = true },
                            back_op_state.compare_mask,
                        );
                        ctx.device.cmdSetStencilWriteMask(
                            command_buffer,
                            .{ .back = true },
                            back_op_state.write_mask,
                        );
                        ctx.device.cmdSetStencilReference(
                            command_buffer,
                            .{ .back = true },
                            back_op_state.reference,
                        );
                    } else {
                        ctx.device.cmdSetStencilTestEnable(command_buffer, .false);
                    }
                    ctx.device.cmdBindPipeline(command_buffer, .graphics, pipeline.pipeline);
                },
                .draw_indexed => |command| {
                    const location = ctx.buffer_allocator.bufferOffset(@backingInt(command.index_buffer));
                    ctx.device.cmdBindIndexBuffer(command_buffer, location.buffer, location.offset, .uint32);
                    ctx.device.cmdPushConstants(
                        command_buffer,
                        ctx.pipeline_layout,
                        .{ .vertex = true, .fragment = true, .compute = true },
                        0,
                        @sizeOf(rhi.DeviceAddress),
                        &command.root_data,
                    );
                    ctx.device.cmdDrawIndexed(command_buffer, command.index_count, command.instance_count, 0, 0, 0);
                },
                else => log.err("command not implemented: {}", .{command_union}),
            }
        }
    }

    const swapchain_barriers = try arena.alloc(vk.ImageMemoryBarrier2, presents.items.len);
    for (presents.items, 0..) |present, i| {
        const swapchain = ctx.swapchain_pool.get(present.swapchain_handle);
        swapchain_barriers[i] = .{
            .src_stage_mask = .{},
            .src_access_mask = .{},
            .dst_stage_mask = .{ .color_attachment_output = true },
            .dst_access_mask = .{ .color_attachment_write = true },
            .image = swapchain.images[swapchain.image_index.?],
            .old_layout = .undefined,
            .new_layout = .attachment_optimal,
            .src_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
            .dst_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
            .subresource_range = .{
                .aspect_mask = .{ .color = true },
                .base_array_layer = 0,
                .base_mip_level = 0,
                .layer_count = 1,
                .level_count = 1,
            },
        };
    }
    ctx.device.cmdPipelineBarrier2(command_buffer, &.{
        .image_memory_barrier_count = @intCast(swapchain_barriers.len),
        .p_image_memory_barriers = swapchain_barriers.ptr,
    });
    // TODO copy from src textures to swapchain images
    // will be done using a a full screen triangle draw, since copy/blit is not always supported
    for (presents.items, 0..) |present, i| {
        const swapchain = ctx.swapchain_pool.get(present.swapchain_handle);
        swapchain_barriers[i] = .{
            .src_stage_mask = .{ .color_attachment_output = true },
            .src_access_mask = .{ .color_attachment_write = true },
            .dst_stage_mask = .{ .all_commands = true },
            .dst_access_mask = .{ .memory_read = true }, // is there a specific access for present?
            .image = swapchain.images[swapchain.image_index.?],
            .old_layout = .attachment_optimal,
            .new_layout = .present_src_khr,
            .src_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
            .dst_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
            .subresource_range = .{
                .aspect_mask = .{ .color = true },
                .base_array_layer = 0,
                .base_mip_level = 0,
                .layer_count = 1,
                .level_count = 1,
            },
        };
    }
    ctx.device.cmdPipelineBarrier2(command_buffer, &.{
        .image_memory_barrier_count = @intCast(swapchain_barriers.len),
        .p_image_memory_barriers = swapchain_barriers.ptr,
    });

    ctx.device.endCommandBuffer(command_buffer) catch |e| return asContextError(e);

    presents = presents;

    const semaphore_wait_infos = try arena.alloc(vk.SemaphoreSubmitInfo, presents.items.len);
    const semaphore_submit_infos = try arena.alloc(vk.SemaphoreSubmitInfo, presents.items.len + 1);
    semaphore_submit_infos[0] = .{
        .semaphore = ctx.graphics_queue.semaphore,
        .value = ctx.graphics_queue.value + 1,
        .stage_mask = .{ .all_commands = true },
        .device_index = 0,
    };
    for (presents.items, 0..) |present, i| {
        const swapchain = ctx.swapchain_pool.get(present.swapchain_handle);
        semaphore_wait_infos[i] = .{
            .semaphore = swapchain.acquire_semaphore,
            .value = 0, // binary
            .stage_mask = .{ .all_commands = true },
            .device_index = 0,
        };
        semaphore_submit_infos[i + 1] = .{
            .semaphore = swapchain.release_semaphores[swapchain.image_index.?],
            .value = 0, // binary
            .stage_mask = .{ .all_commands = true },
            .device_index = 0,
        };
    }
    const graphics_submit_info: vk.SubmitInfo2 = .{
        .command_buffer_info_count = 1,
        .wait_semaphore_info_count = @intCast(semaphore_wait_infos.len),
        .p_wait_semaphore_infos = semaphore_wait_infos.ptr,
        .p_command_buffer_infos = &.{.{
            .command_buffer = command_buffer,
            .device_mask = 0,
        }},
        .signal_semaphore_info_count = @intCast(semaphore_submit_infos.len),
        .p_signal_semaphore_infos = semaphore_submit_infos.ptr,
    };
    ctx.graphics_queue.queue.submit2(
        &.{graphics_submit_info},
        .null,
    ) catch |e| return asContextError(e);
    ctx.graphics_queue.value += 1;
    ctx.command_pool_depot.pushAssumeCapacity(
        command_pool,
        ctx.graphics_queue.value,
    );
    for (presents.items) |present| {
        const swapchain = ctx.swapchain_pool.get(present.swapchain_handle);
        ctx.acquire_semaphore_depot.pushAssumeCapacity(
            swapchain.acquire_semaphore,
            ctx.graphics_queue.value,
        );
        swapchain.acquire_semaphore = .null;
    }

    const image_indices = try arena.alloc(u32, presents.items.len);
    const swapchains = try arena.alloc(vk.SwapchainKHR, presents.items.len);
    const wait_semaphores = try arena.alloc(vk.Semaphore, presents.items.len);
    const results = try arena.alloc(vk.Result, presents.items.len);
    for (presents.items, 0..) |present, i| {
        const swapchain = ctx.swapchain_pool.get(present.swapchain_handle);
        image_indices[i] = swapchain.image_index.?;
        swapchains[i] = swapchain.swapchain;
        wait_semaphores[i] = swapchain.release_semaphores[swapchain.image_index.?];
    }
    if (presents.items.len > 0) {
        _ = ctx.present_queue.queue.presentKHR(&.{
            .wait_semaphore_count = @intCast(wait_semaphores.len),
            .p_wait_semaphores = wait_semaphores.ptr,
            .swapchain_count = @intCast(presents.items.len),
            .p_swapchains = swapchains.ptr,
            .p_image_indices = image_indices.ptr,
            .p_results = results.ptr,
        }) catch |e| switch (e) {
            // NOTE success and suboptimal are not errors
            error.OutOfDateKHR => {}, // handle at a swapchain level
            // not sure about SurfaceLostKHR; probably fine if general error, since acquire will trigger it per swapchain
            else => return asContextError(e),
        };
        for (results, 0..) |result, i| {
            const swapchain = ctx.swapchain_pool.get(presents.items[i].swapchain_handle);
            switch (result) {
                .suboptimal_khr, .error_out_of_date_khr => swapchain.must_recreate = true,
                else => {},
            }
            swapchain.image_index = null;
        }
    }

    // TODO queue free the temporary memory in the command lists?

    return @fromBackingInt(ctx.graphics_queue.value);
}

fn wait(ptr: *anyopaque, fence: rhi.Fence, timeout: u64) rhi.Context.Error!void {
    const ctx: *Context = @ptrCast(@alignCast(ptr));
    const semaphore_value = @backingInt(fence);
    const result = ctx.device.waitSemaphores(&.{
        .semaphore_count = 1,
        .p_semaphores = @ptrCast(&ctx.graphics_queue.semaphore),
        .p_values = @ptrCast(&semaphore_value),
    }, timeout) catch |e| return asContextError(e);
    if (result == .timeout) return error.Timeout;
}

fn getCommandPool(
    ctx: *Context,
    semaphore_value: u64,
) !CommandPool {
    const depot = &ctx.command_pool_depot;
    const command_pool = depot.pop(semaphore_value) orelse blk: {
        try depot.addCapacity();
        const pool = try ctx.device.createCommandPool(&.{
            .flags = .{},
            .queue_family_index = ctx.graphics_queue.family,
        }, null);
        errdefer ctx.device.destroyCommandPool(pool, null);
        var buffer: vk.CommandBuffer = undefined;
        try ctx.device.allocateCommandBuffers(&.{
            .command_pool = pool,
            .level = .primary,
            .command_buffer_count = 1,
        }, @ptrCast(&buffer));
        errdefer ctx.device.freeCommandBuffers(pool, 1, &buffer);
        break :blk CommandPool{
            .pool = pool,
            .buffer = buffer,
        };
    };
    try ctx.device.resetCommandPool(command_pool.pool, .{});
    return command_pool;
}

fn sweep(ctx: *Context, semaphore_value: u64) void {
    var i = ctx.deferred_destruction_queue.items.len;
    while (i > 0) {
        i -= 1;
        const item = ctx.deferred_destruction_queue.items[i];
        if (semaphore_value < item.semaphore_value) continue;

        switch (item.object) {
            .graphics_pipeline_handle => |pipeline_handle| {
                const pipeline = ctx.graphics_pipeline_pool.get(pipeline_handle);
                ctx.device.destroyPipeline(pipeline.pipeline, null);
                ctx.graphics_pipeline_pool.release(pipeline_handle);
            },
        }
        _ = ctx.deferred_destruction_queue.swapRemove(i);
    }
}

fn initInstance(
    ctx: *Context,
    arena: std.mem.Allocator,
    platform: Platform,
    config: Config,
) !void {
    var all_layers: std.ArrayList([*:0]const u8) = .empty;
    try all_layers.appendSlice(arena, &layers);
    if (config.enable_validation) try all_layers.appendSlice(arena, &debug_layers);
    const available_layers = try ctx.base.enumerateInstanceLayerPropertiesAlloc(arena);
    for (all_layers.items) |req| {
        const req_name = std.mem.sliceTo(req, 0);
        var supported = false;
        for (available_layers) |ava| {
            const ava_name = std.mem.sliceTo(&ava.layer_name, 0);
            if (!std.mem.eql(u8, req_name, ava_name)) continue;
            supported = true;
            break;
        }
        if (!supported) {
            log.err("Unsupported layer: {s}", .{req_name});
            return error.UnsupportedLayer;
        }
    }

    const platform_extensions = try platform.getRequiredInstanceExtensions();
    var all_extensions: std.ArrayList([*:0]const u8) = .empty;
    try all_extensions.appendSlice(arena, platform_extensions);
    outer: for (instance_extensions) |ext1| {
        for (all_extensions.items) |ext2| if (std.mem.eql(
            u8,
            std.mem.sliceTo(ext1, 0),
            std.mem.sliceTo(ext2, 0),
        )) continue :outer;
        try all_extensions.append(arena, ext1);
    }
    if (config.enable_debug) outer: for (debug_instance_extensions) |ext1| {
        for (all_extensions.items) |ext2| if (std.mem.eql(
            u8,
            std.mem.sliceTo(ext1, 0),
            std.mem.sliceTo(ext2, 0),
        )) continue :outer;
        try all_extensions.append(arena, ext1);
    };
    const available_exts = try ctx.base.enumerateInstanceExtensionPropertiesAlloc(null, arena);
    for (all_extensions.items) |req| {
        const req_name = std.mem.sliceTo(req, 0);
        var supported = false;
        for (available_exts) |ava| {
            const ava_name = std.mem.sliceTo(&ava.extension_name, 0);
            if (!std.mem.eql(u8, req_name, ava_name)) continue;
            supported = true;
            break;
        }
        if (!supported) {
            log.err("Unsupported instance extension: {s}", .{req_name});
            return error.UnsupportedInstanceExtension;
        }
    }

    const available_versions = try ctx.base.enumerateInstanceVersion();
    if (available_versions < api_version) {
        log.err("Unsupported instance version: {}", .{api_version});
        return error.UnsupportedInstanceVersion;
    }

    // TODO take engine name an versions in config
    const app_info = vk.ApplicationInfo{
        .p_application_name = config.name,
        .application_version = 0,
        .p_engine_name = null,
        .engine_version = 0,
        .api_version = api_version,
    };
    const create_info = vk.InstanceCreateInfo{
        .p_application_info = &app_info,
        .enabled_layer_count = @intCast(all_layers.items.len),
        .pp_enabled_layer_names = all_layers.items.ptr,
        .enabled_extension_count = @intCast(all_extensions.items.len),
        .pp_enabled_extension_names = all_extensions.items.ptr,
    };
    const instance_handle = try ctx.base.createInstance(&create_info, null);
    const vki = try ctx.gpa.create(vk.InstanceWrapper);
    errdefer ctx.gpa.destroy(vki);
    vki.* = .load(instance_handle, ctx.base.dispatch.vkGetInstanceProcAddr.?);
    ctx.instance = .init(instance_handle, vki);
}

fn deinitInstance(ctx: *Context) void {
    ctx.instance.destroyInstance(null);
    ctx.gpa.destroy(ctx.instance.wrapper);
}

const PhysicalDeviceCandidate = struct {
    device: vk.PhysicalDevice,

    properties: vk.PhysicalDeviceProperties,
    descriptor_indexing_properties: vk.PhysicalDeviceDescriptorIndexingProperties,
    memory_properties: vk.PhysicalDeviceMemoryProperties,
    features: vk.PhysicalDeviceFeatures,
    features_1_1: vk.PhysicalDeviceVulkan11Features,
    features_1_2: vk.PhysicalDeviceVulkan12Features,
    features_1_3: vk.PhysicalDeviceVulkan13Features,

    graphics_queue_family: u32,
    present_queue_family: u32,

    fn init(
        arena: std.mem.Allocator,
        instance: vk.InstanceProxy,
        dev: vk.PhysicalDevice,
        surface: vk.SurfaceKHR,
    ) !PhysicalDeviceCandidate {
        var candidate = PhysicalDeviceCandidate{
            .device = dev,
            .properties = undefined,
            .descriptor_indexing_properties = undefined,
            .memory_properties = instance.getPhysicalDeviceMemoryProperties(dev),
            .features = undefined,
            .features_1_1 = .{},
            .features_1_2 = .{},
            .features_1_3 = .{},
            .graphics_queue_family = std.math.maxInt(u32),
            .present_queue_family = std.math.maxInt(u32),
        };

        var descriptor_indexing_properties: vk.PhysicalDeviceDescriptorIndexingProperties = undefined;
        descriptor_indexing_properties.s_type = .physical_device_descriptor_indexing_properties;
        descriptor_indexing_properties.p_next = null;
        var properties2: vk.PhysicalDeviceProperties2 = .{
            .p_next = &descriptor_indexing_properties,
            .properties = undefined,
        };
        instance.getPhysicalDeviceProperties2(dev, &properties2);
        candidate.properties = properties2.properties;
        candidate.descriptor_indexing_properties = descriptor_indexing_properties;

        candidate.features_1_2.p_next = &candidate.features_1_3;
        candidate.features_1_1.p_next = &candidate.features_1_2;
        var features2: vk.PhysicalDeviceFeatures2 = .{
            .p_next = &candidate.features_1_1,
            .features = undefined,
        };
        instance.getPhysicalDeviceFeatures2(candidate.device, &features2);
        candidate.features = features2.features;
        candidate.features_1_1.p_next = null;
        candidate.features_1_2.p_next = null;
        candidate.features_1_3.p_next = null;

        // graphics queue must support graphics (and compute and transfer)
        // present queue should preferably be same as graphics
        const queue_families =
            try instance.getPhysicalDeviceQueueFamilyPropertiesAlloc(dev, arena);
        for (queue_families, 0..) |family, i| {
            if (!family.queue_flags.graphics) continue;
            if (try instance.getPhysicalDeviceSurfaceSupportKHR(
                candidate.device,
                @intCast(i),
                surface,
            ) != .true) continue;
            candidate.graphics_queue_family = @intCast(i);
            candidate.present_queue_family = @intCast(i);
            break;
        } else {
            // no graphics + present
            // select graphics
            for (queue_families, 0..) |family, i| {
                if (!family.queue_flags.graphics) continue;
                candidate.graphics_queue_family = @intCast(i);
                break;
            }
            // select present
            for (queue_families, 0..) |_, i| {
                if (try instance.getPhysicalDeviceSurfaceSupportKHR(
                    candidate.device,
                    @intCast(i),
                    surface,
                ) != .true) continue;
                candidate.present_queue_family = @intCast(i);
                break;
            }
        }

        return candidate;
    }

    fn checkExtensionSupport(
        candidate: *const PhysicalDeviceCandidate,
        arena: std.mem.Allocator,
        instance: vk.InstanceProxy,
        config: Config,
    ) !bool {
        const available_exts = try instance.enumerateDeviceExtensionPropertiesAlloc(
            candidate.device,
            null,
            arena,
        );

        for (if (config.enable_validation)
            device_extensions ++ debug_device_extensions
        else
            device_extensions) |req|
        {
            const req_name = std.mem.sliceTo(req, 0);
            var supported = false;

            for (available_exts) |ava| {
                const ava_name = std.mem.sliceTo(&ava.extension_name, 0);
                if (!std.mem.eql(u8, req_name, ava_name)) continue;
                supported = true;
                break;
            }

            if (!supported) {
                log.info("Unsupported instance extension: {s}", .{req_name});
                return false;
            }
        }
        return true;
    }

    fn checkFeatureSupport(candidate: *const PhysicalDeviceCandidate) !bool {
        const features_info = @typeInfo(vk.PhysicalDeviceFeatures).@"struct";
        inline for (features_info.field_names, features_info.field_types) |n, t| {
            if (t != vk.Bool32) continue;
            if (@field(device_features, n) == .false) continue;
            if (@field(candidate.features, n) == .false) {
                log.debug("Unsupported physical device feature: {s}", .{n});
                return false;
            }
        }
        const features_1_1_info = @typeInfo(vk.PhysicalDeviceVulkan11Features).@"struct";
        inline for (features_1_1_info.field_names, features_1_1_info.field_types) |n, t| {
            if (t != vk.Bool32) continue;
            if (@field(device_features_1_1, n) == .false) continue;
            if (@field(candidate.features_1_1, n) == .false) {
                log.debug("Unsupported physical device feature: {s}", .{n});
                return false;
            }
        }
        const features_1_2_info = @typeInfo(vk.PhysicalDeviceVulkan12Features).@"struct";
        inline for (features_1_2_info.field_names, features_1_2_info.field_types) |n, t| {
            if (t != vk.Bool32) continue;
            if (@field(device_features_1_2, n) == .false) continue;
            if (@field(candidate.features_1_2, n) == .false) {
                log.debug("Unsupported physical device feature: {s}", .{n});

                return false;
            }
        }
        const features_1_3_info = @typeInfo(vk.PhysicalDeviceVulkan13Features).@"struct";
        inline for (features_1_3_info.field_names, features_1_3_info.field_types) |n, t| {
            if (t != vk.Bool32) continue;
            if (@field(device_features_1_3, n) == .false) continue;
            if (@field(candidate.features_1_3, n) == .false) {
                log.debug("Unsupported physical device feature: {s}", .{n});
                return false;
            }
        }
        return true;
    }

    /// pick the discrete gpu with the most memory
    fn cmp(ctx: void, a: PhysicalDeviceCandidate, b: PhysicalDeviceCandidate) bool {
        _ = ctx;
        if (cmpDeviceType(a, b)) |result| return result;
        if (cmpMemory(a, b)) |result| return result;

        return true;
    }

    fn cmpDeviceType(a: PhysicalDeviceCandidate, b: PhysicalDeviceCandidate) ?bool {
        const dta: i32 = switch (a.properties.device_type) {
            .discrete_gpu => 2,
            .integrated_gpu, .virtual_gpu => 1,
            else => 0,
        };
        const dtb: i32 = switch (b.properties.device_type) {
            .discrete_gpu => 2,
            .integrated_gpu, .virtual_gpu => 1,
            else => 0,
        };
        if (dtb == dta) return null;
        return dta > dtb;
    }

    fn cmpMemory(a: PhysicalDeviceCandidate, b: PhysicalDeviceCandidate) ?bool {
        var ha: i64 = 0;
        for (a.memory_properties.memory_heaps[0..a.memory_properties.memory_heap_count]) |heap| {
            if (!heap.flags.device_local) continue;
            ha += @intCast(heap.size);
        }
        var hb: i64 = 0;
        for (b.memory_properties.memory_heaps[0..b.memory_properties.memory_heap_count]) |heap| {
            if (!heap.flags.device_local) continue;
            hb += @intCast(heap.size);
        }
        if (ha == hb) return null;
        return hb > ha;
    }
};

fn initDevice(
    ctx: *Context,
    arena: std.mem.Allocator,
    config: Config,
    window: ?rhi.Window,
) !void {
    const devices = try ctx.instance.enumeratePhysicalDevicesAlloc(arena);
    var candidates: std.ArrayList(PhysicalDeviceCandidate) =
        try .initCapacity(arena, devices.len);

    // construct a temporary surface used to identify devices that can present
    var surface: vk.SurfaceKHR = .null;
    if (window) |w| surface = try ctx.platform.createWindowSurface(ctx.instance.handle, w);
    defer if (surface != .null) ctx.instance.destroySurfaceKHR(surface, null);

    for (devices) |dev| {
        const candidate: PhysicalDeviceCandidate =
            try .init(arena, ctx.instance, dev, surface);
        const name = std.mem.sliceTo(&candidate.properties.device_name, 0);

        if (!try candidate.checkExtensionSupport(arena, ctx.instance, config)) {
            log.debug("Cannot pick {s}: Unsupported device extensions", .{name});
            continue;
        }
        if (!try candidate.checkFeatureSupport()) {
            log.debug("Cannot pick {s}: Unsupported physical device features", .{name});
            continue;
        }
        if (candidate.graphics_queue_family == std.math.maxInt(u32)) {
            log.debug("Cannot pick {s}: No graphics queue", .{name});
            continue;
        }
        if (candidate.present_queue_family == std.math.maxInt(u32)) {
            log.debug("Cannot pick {s}: No present queue", .{name});
            continue;
        }

        log.debug("Added {s} as a candidate physical device", .{name});
        candidates.appendAssumeCapacity(candidate);
    }

    if (candidates.items.len == 0) {
        log.err("No compatible physical device", .{});
        return error.NoCompatiblePhysicalDevice;
    }
    std.sort.insertion(
        PhysicalDeviceCandidate,
        candidates.items,
        {},
        PhysicalDeviceCandidate.cmp,
    );
    const candidate = candidates.items[0];
    log.info(
        "Selected physical device: {s}",
        .{std.mem.sliceTo(&candidate.properties.device_name, 0)},
    );
    log.debug(
        "Graphics queue family: {}",
        .{candidates.items[0].graphics_queue_family},
    );
    log.debug(
        "Present queue family: {}",
        .{candidates.items[0].present_queue_family},
    );

    var queue_create_infos: std.AutoArrayHashMapUnmanaged(u32, vk.DeviceQueueCreateInfo) = .empty;
    try queue_create_infos.put(arena, candidate.graphics_queue_family, .{
        .queue_family_index = candidate.graphics_queue_family,
        .queue_count = 1,
        .p_queue_priorities = @ptrCast(&@as(f32, 1.0)),
    });
    try queue_create_infos.put(arena, candidate.present_queue_family, .{
        .queue_family_index = candidate.present_queue_family,
        .queue_count = 1,
        .p_queue_priorities = @ptrCast(&@as(f32, 1.0)),
    });
    const create_info = vk.DeviceCreateInfo{
        .queue_create_info_count = @intCast(queue_create_infos.count()),
        .p_queue_create_infos = queue_create_infos.values().ptr,
        .p_enabled_features = &device_features,
        .enabled_extension_count = @intCast(device_extensions.len),
        .pp_enabled_extension_names = @ptrCast(&device_extensions),
        .p_next = &device_features_1_1,
    };

    const device_handle = try ctx.instance.createDevice(candidate.device, &create_info, null);
    const vkd = try ctx.gpa.create(vk.DeviceWrapper);
    errdefer ctx.gpa.destroy(vkd);
    vkd.* = .load(device_handle, ctx.instance.wrapper.dispatch.vkGetDeviceProcAddr.?);
    ctx.device = .init(device_handle, vkd);

    ctx.queue_family_indices = try ctx.gpa.alloc(u32, queue_create_infos.count());

    // for each unique queue, create the physical queue
    for (queue_create_infos.keys(), 0..) |queue_family_index, i| {
        const physical_queue = try ctx.gpa.create(PhysicalQueue);
        physical_queue.family = queue_family_index;
        physical_queue.queue = .init(
            ctx.device.getDeviceQueue(queue_family_index, 0),
            ctx.device.wrapper,
        );
        physical_queue.value = 0;
        physical_queue.semaphore = ctx.device.createSemaphore(&.{
            .p_next = &vk.SemaphoreTypeCreateInfo{
                .semaphore_type = .timeline,
                .initial_value = 0,
            },
        }, null) catch return error.Unknown; // TODO

        // then assign it to all queues that share that family
        if (candidate.graphics_queue_family == queue_family_index) {
            ctx.graphics_queue = physical_queue;
        }
        if (candidate.present_queue_family == queue_family_index) {
            ctx.present_queue = physical_queue;
        }
        ctx.queue_family_indices[i] = queue_family_index;
    }

    ctx.physical_device = candidate.device;
    ctx.physical_device_properties = candidate.properties;
    ctx.physical_device_descriptor_indexing_properties = candidate.descriptor_indexing_properties;
    ctx.physical_device_memory_properties = candidate.memory_properties;

    for (ctx.queue_family_indices, 0..) |q0, i| {
        for (ctx.queue_family_indices, 0..) |q1, j| {
            if (i == j) continue;
            std.debug.assert(q0 != q1);
        }
    }
}

fn deinitDevice(ctx: *Context) void {
    if (ctx.present_queue != ctx.graphics_queue) {
        ctx.device.destroySemaphore(ctx.present_queue.semaphore, null);
        ctx.gpa.destroy(ctx.present_queue);
    }
    ctx.device.destroySemaphore(ctx.graphics_queue.semaphore, null);
    ctx.gpa.destroy(ctx.graphics_queue);
    ctx.gpa.free(ctx.queue_family_indices);

    ctx.device.destroyDevice(null);
    ctx.gpa.destroy(ctx.device.wrapper);
    ctx.physical_device = undefined;
}

fn initPipelineLayout(ctx: *Context) !void {
    // TODO we should maybe check the limits just in case and limit further if broken
    // however, these are within the minimum required, so safe if the driver is compliant
    const bindings: [3]vk.DescriptorSetLayoutBinding = .{ .{
        .binding = 0,
        .descriptor_type = .sampled_image,
        .descriptor_count = 256 * 1024,
        .stage_flags = .{ .vertex = true, .fragment = true, .compute = true },
    }, .{
        .binding = 1,
        .descriptor_type = .storage_image,
        .descriptor_count = 256 * 1024,
        .stage_flags = .{ .vertex = true, .fragment = true, .compute = true },
    }, .{
        .binding = 2,
        .descriptor_type = .sampler,
        .descriptor_count = 1024,
        .stage_flags = .{ .vertex = true, .fragment = true, .compute = true },
    } };
    const binding_flags: [3]vk.DescriptorBindingFlags = .{ .{
        .update_after_bind = true,
        .update_unused_while_pending = true,
        .partially_bound = true,
    }, .{
        .update_after_bind = true,
        .update_unused_while_pending = true,
        .partially_bound = true,
    }, .{
        .update_after_bind = true,
        .update_unused_while_pending = true,
        .partially_bound = true,
    } };

    ctx.descriptor_set_layout = try ctx.device.createDescriptorSetLayout(&.{
        .binding_count = 3,
        .flags = .{ .update_after_bind_pool = true },
        .p_bindings = @ptrCast(&bindings[0]),
        .p_next = &vk.DescriptorSetLayoutBindingFlagsCreateInfo{
            .binding_count = 3,
            .p_binding_flags = @ptrCast(&binding_flags[0]),
        },
    }, null);
    errdefer ctx.device.destroyDescriptorSetLayout(ctx.descriptor_set_layout, null);
    ctx.pipeline_layout = try ctx.device.createPipelineLayout(&.{
        .set_layout_count = 1,
        .p_set_layouts = @ptrCast(&ctx.descriptor_set_layout),
        .push_constant_range_count = 1,
        .p_push_constant_ranges = @ptrCast(&vk.PushConstantRange{
            .stage_flags = .{ .vertex = true, .fragment = true, .compute = true },
            .offset = 0,
            .size = @sizeOf(u64),
        }),
    }, null);
    errdefer ctx.device.destroyPipelineLayout(ctx.pipeline_layout, null);

    const pool_sizes = [3]vk.DescriptorPoolSize{
        .{ .type = .sampled_image, .descriptor_count = 256 * 1024 },
        .{ .type = .storage_image, .descriptor_count = 256 * 1024 },
        .{ .type = .sampler, .descriptor_count = 1024 },
    };
    ctx.descriptor_pool = try ctx.device.createDescriptorPool(&.{
        .flags = .{ .update_after_bind = true },
        .max_sets = 1,
        .pool_size_count = @intCast(pool_sizes.len),
        .p_pool_sizes = &pool_sizes,
    }, null);
    errdefer ctx.device.destroyDescriptorPool(ctx.descriptor_pool, null);

    ctx.descriptor_set = .null;
    try ctx.device.allocateDescriptorSets(&.{
        .descriptor_pool = ctx.descriptor_pool,
        .descriptor_set_count = 1,
        .p_set_layouts = @ptrCast(&ctx.descriptor_set_layout),
    }, @ptrCast(&ctx.descriptor_set));
}

fn deinitPipelineLayout(ctx: *Context) void {
    // NOTE freeing the pool frees the set
    ctx.device.destroyDescriptorPool(ctx.descriptor_pool, null);
    ctx.device.destroyPipelineLayout(ctx.pipeline_layout, null);
    ctx.device.destroyDescriptorSetLayout(ctx.descriptor_set_layout, null);
}

pub const BufferAllocator = struct {
    const Slab = struct {
        const slab_size = 256 * 1024 * 1024;
        const granularity = 64;

        allocator: OffsetAllocator,
        memory: vk.DeviceMemory,
        buffer: vk.Buffer,
        device_address: u64,
    };

    const SubAllocation = struct {
        slab: *Slab,
        allocation: OffsetAllocation,
        device_address: u64,
        size: u64,
    };

    const Deferred = struct {
        semaphore_value: u64,
        device_address: u64,
    };

    ctx: *Context,
    slabs: std.ArrayList(Slab),
    subs: std.ArrayList(SubAllocation),
    queue: std.ArrayList(Deferred),

    pub fn init(ctx: *Context) !BufferAllocator {
        return .{
            .ctx = ctx,
            .slabs = .empty,
            .subs = .empty,
            .queue = .empty,
        };
    }

    pub fn deinit(allocator: *BufferAllocator) void {
        // free suballocations that are no longer in use
        var i = allocator.queue.items.len;
        while (i > 0) {
            const device_address = allocator.queue.items[i - 1].device_address;
            _ = allocator.queue.swapRemove(i - 1);
            for (allocator.subs.items, 0..) |sub, j| {
                if (device_address < sub.device_address) continue;
                if (device_address >= sub.device_address + sub.size) continue;
                sub.slab.allocator.free(sub.allocation);
                _ = allocator.subs.swapRemove(j);
                break;
            }
            i -= 1;
        }
        for (allocator.subs.items) |sub| {
            log.debug(
                "Buffer allocation (device_address: {} size: {}) leaked",
                .{ sub.device_address, sub.size },
            );
        }
        allocator.subs.deinit(allocator.ctx.gpa);
        allocator.queue.deinit(allocator.ctx.gpa);

        for (allocator.slabs.items) |*slab| {
            allocator.ctx.device.destroyBuffer(slab.buffer, null);
            allocator.ctx.device.freeMemory(slab.memory, null);
            slab.allocator.deinit(allocator.ctx.gpa);
        }
        allocator.slabs.deinit(allocator.ctx.gpa);
        allocator.* = undefined;
    }

    /// semaphore_value should be the current value of the semaphore
    pub fn alloc(
        allocator: *BufferAllocator,
        size: u64,
        semaphore_value: u64,
    ) !u64 {
        const granule_size: u32 = @intCast((size + Slab.granularity - 1) / Slab.granularity);

        // free suballocations that are no longer in use
        var i = allocator.queue.items.len;
        while (i > 0) {
            if (semaphore_value >= allocator.queue.items[i - 1].semaphore_value) {
                const device_address = allocator.queue.items[i - 1].device_address;
                _ = allocator.queue.swapRemove(i - 1);
                for (allocator.subs.items, 0..) |sub, j| {
                    if (device_address < sub.device_address) continue;
                    if (device_address >= sub.device_address + sub.size) continue;
                    sub.slab.allocator.free(sub.allocation);
                    _ = allocator.subs.swapRemove(j);
                    break;
                }
            } else {
                i -= 1;
            }
        }
        // ensure that we have a spot for this allocation in the deferred destruction queue
        try allocator.queue.ensureUnusedCapacity(allocator.ctx.gpa, allocator.subs.items.len + 1);

        // ideally there should be some allocation policy where we
        // try to allocate into the most full slab first (i think?)
        // because emptying slabs as much as possible is defragmentation
        for (allocator.slabs.items) |*slab| {
            try allocator.subs.ensureUnusedCapacity(allocator.ctx.gpa, 1);
            const allocation = slab.allocator.allocate(granule_size) catch continue;
            const device_address = slab.device_address + allocation.offset * Slab.granularity;
            std.debug.assert(device_address % Slab.granularity == 0);
            const suballocation = allocator.subs.addOneAssumeCapacity();
            suballocation.* = .{
                .slab = slab,
                .allocation = allocation,
                .device_address = device_address,
                .size = size,
            };
            return device_address;
        }

        // no allocation possible with extant slabs, make a new one
        try allocator.addSlab();
        return allocator.alloc(size, semaphore_value);
    }

    /// semaphore_value should be the value when the final use is done
    pub fn queueFree(
        allocator: *BufferAllocator,
        device_address: u64,
        semaphore_value: u64,
    ) void {
        allocator.queue.appendAssumeCapacity(.{
            .semaphore_value = semaphore_value,
            .device_address = device_address,
        });
    }

    pub fn bufferOffset(
        allocator: *BufferAllocator,
        device_address: u64,
    ) struct {
        buffer: vk.Buffer,
        offset: u64,
    } {
        for (allocator.subs.items) |sub| {
            if (device_address < sub.device_address) continue;
            if (device_address >= sub.device_address + sub.size) continue;
            return .{
                .buffer = sub.slab.buffer,
                .offset = sub.allocation.offset * Slab.granularity,
            };
        }
        unreachable; // pointer is invalid
        // NOTE should this be an error instead?
        // i don't think so, it's equivalent to dereferencing an invalid pointer
        // which is also not a runtime error but a panic in debug (at best)
        // so this is equivalent semantics
    }

    fn addSlab(allocator: *BufferAllocator) !void {
        // todo ensure that the slab size is within minimum limits
        const buffer_info: vk.BufferCreateInfo = .{
            .size = Slab.slab_size,
            .flags = .{ .device_address_capture_replay = allocator.ctx.config.enable_debug },
            .usage = .{
                .transfer_src = true,
                .transfer_dst = true,
                .storage_buffer = true,
                .index_buffer = true,
                .indirect_buffer = true,
                .shader_device_address = true,
            },
            .sharing_mode = .exclusive, // we only use graphics queue anyway
            .p_queue_family_indices = @ptrCast(&allocator.ctx.graphics_queue.family),
            .queue_family_index_count = 1,
        };
        const device_buffer = try allocator.ctx.device.createBuffer(&buffer_info, null);
        errdefer allocator.ctx.device.destroyBuffer(device_buffer, null);

        var dedicated_memreq: vk.MemoryDedicatedRequirements = .{
            .prefers_dedicated_allocation = .false,
            .requires_dedicated_allocation = .false,
        };
        var buffer_memreq: vk.MemoryRequirements2 = .{
            .p_next = &dedicated_memreq,
            .memory_requirements = undefined,
        };
        allocator.ctx.device.getBufferMemoryRequirements2(&.{
            .buffer = device_buffer,
        }, &buffer_memreq);
        buffer_memreq.memory_requirements.alignment = @max(
            buffer_memreq.memory_requirements.alignment,
            Slab.granularity,
        );

        var memory_type_index: u32 = undefined;
        var best_score: i32 = -999;

        const memory_types = allocator.ctx.physical_device_memory_properties.memory_types;
        const memory_type_count = allocator.ctx.physical_device_memory_properties.memory_type_count;
        for (memory_types[0..memory_type_count], 0..) |memory_type, i| {
            // hard requirements
            if (buffer_memreq.memory_requirements.memory_type_bits &
                (@as(u32, 1) << @intCast(i)) == 0) continue;
            // soft requirements
            var score: i32 = 0;
            if (memory_type.property_flags.device_local) score += 1;
            if (score > best_score) {
                best_score = score;
                memory_type_index = @intCast(i);
            }
        }
        if (best_score == -999) return error.NoMemoryType;

        // dedicated allocation
        const dedicated_info: vk.MemoryDedicatedAllocateInfo = .{
            .buffer = device_buffer,
        };
        const alloc_flags: vk.MemoryAllocateFlagsInfo = .{
            .device_mask = 0,
            .p_next = &dedicated_info,
            .flags = .{
                .device_address = true,
                .device_address_capture_replay = allocator.ctx.config.enable_debug,
            },
        };
        const memory = try allocator.ctx.device.allocateMemory(&.{
            .allocation_size = buffer_memreq.memory_requirements.size,
            .memory_type_index = memory_type_index,
            .p_next = &alloc_flags,
        }, null);
        errdefer allocator.ctx.device.freeMemory(memory, null);
        try allocator.ctx.device.bindBufferMemory(device_buffer, memory, 0);

        const device_address = allocator.ctx.device.getBufferDeviceAddress(&.{
            .buffer = device_buffer,
        });

        const slab = try allocator.slabs.addOne(allocator.ctx.gpa);
        errdefer _ = allocator.slabs.pop();
        slab.* = .{
            .memory = memory,
            .allocator = try .init(
                allocator.ctx.gpa,
                Slab.slab_size / Slab.granularity,
                Slab.slab_size / Slab.granularity,
            ),
            .buffer = device_buffer,
            .device_address = device_address,
        };
    }
};

const TextureAllocator = struct {
    const Slab = struct {
        const slab_size = 256 * 1024 * 1024;
        const granularity = 64;

        memory_type_index: u32,
        allocator: OffsetAllocator,
        memory: vk.DeviceMemory,
    };

    const Deferred = struct {
        semaphore_value: u64,
        texture_handle: rhi.Texture,
    };

    ctx: *Context,
    slabs: std.ArrayList(Slab),
    queue: std.ArrayList(Deferred),
    counter: u32,

    fn init(ctx: *Context) !TextureAllocator {
        return .{
            .ctx = ctx,
            .slabs = .empty,
            .queue = .empty,
            .counter = 0,
        };
    }

    fn deinit(allocator: *TextureAllocator) void {
        for (allocator.slabs.items) |*slab| {
            allocator.ctx.device.freeMemory(slab.memory, null);
            slab.allocator.deinit(allocator.ctx.gpa);
        }
        allocator.slabs.deinit(allocator.ctx.gpa);
        allocator.queue.deinit(allocator.ctx.gpa);
        allocator.* = undefined;
    }

    fn create(
        allocator: *TextureAllocator,
        create_info: rhi.TextureCreateInfo,
        out_views: []rhi.View,
    ) !rhi.Texture {
        // TODO validation of create_info
        std.debug.assert(create_info.views.len == out_views.len);

        const multiformat: bool = blk: {
            const base_format = create_info.format;
            for (create_info.views) |view| {
                if (view.format) |format| {
                    if (format != base_format) break :blk true;
                }
            }
            break :blk false;
        };
        const arrayview: bool = blk: {
            if (create_info.texture_type != .texture_3d) break :blk false;
            for (create_info.views) |view| {
                if (view.view_type == .view_2d_array) break :blk true;
            }
            break :blk false;
        };
        const depth_stencil_format: bool = switch (create_info.format) {
            .s8_uint,
            .d16_unorm,
            .d24_unorm_s8_uint,
            .d32_sfloat,
            .d32_sfloat_s8_uint,
            => true,
            else => false,
        };
        const color_attachment = create_info.usage.attachment and !depth_stencil_format;
        const depth_stencil_attachment = create_info.usage.attachment and depth_stencil_format;

        const image_info: vk.ImageCreateInfo = .{
            .flags = .{
                .mutable_format = multiformat,
                .cube_compatible = create_info.texture_type == .texture_cube or
                    create_info.texture_type == .texture_cube_array,
                .@"2d_array_compatible" = arrayview,
            },
            .image_type = vulkanImageType(create_info.texture_type),
            .format = vulkanFormat(create_info.format),
            .extent = .{
                .width = create_info.size[0],
                .height = create_info.size[1],
                .depth = if (create_info.texture_type == .texture_3d)
                    create_info.size[2]
                else
                    1,
            },
            .mip_levels = create_info.mip_levels,
            .array_layers = if (create_info.texture_type == .texture_3d)
                1
            else
                create_info.size[2],
            .samples = vulkanSampleCount(create_info.samples),
            .tiling = .optimal,
            .usage = .{
                .storage = create_info.usage.storage,
                .sampled = create_info.usage.sampled,
                .transfer_src = create_info.usage.transfer_src,
                .transfer_dst = create_info.usage.transfer_dst,
                .color_attachment = color_attachment,
                .depth_stencil_attachment = depth_stencil_attachment,
            },
            .sharing_mode = .exclusive,
            .initial_layout = .undefined,
        };
        const vk_image = try allocator.ctx.device.createImage(&image_info, null);
        errdefer allocator.ctx.device.destroyImage(vk_image, null);

        if (allocator.ctx.config.enable_debug) {
            try allocator.ctx.device.setDebugUtilsObjectNameEXT(&.{
                .object_type = .image,
                .object_handle = @backingInt(vk_image),
                .p_object_name = create_info.name,
            });
        }

        var dedicated_memreq: vk.MemoryDedicatedRequirements = .{
            .prefers_dedicated_allocation = .false,
            .requires_dedicated_allocation = .false,
        };
        var image_memreq: vk.MemoryRequirements2 = .{
            .p_next = &dedicated_memreq,
            .memory_requirements = undefined,
        };
        allocator.ctx.device.getImageMemoryRequirements2(&.{
            .image = vk_image,
        }, &image_memreq);
        var memory_type_index: u32 = undefined;
        var best_score: i32 = -999999;
        const memory_types = allocator.ctx.physical_device_memory_properties.memory_types;
        const memory_type_count = allocator.ctx.physical_device_memory_properties.memory_type_count;
        for (memory_types[0..memory_type_count], 0..) |memory_type, i| {
            // hard requirements
            if (image_memreq.memory_requirements.memory_type_bits &
                (@as(u32, 1) << @intCast(i)) == 0) continue;
            // soft requirements
            var score: i32 = 0;
            if (memory_type.property_flags.device_local) score += 1;
            if (score > best_score) {
                best_score = score;
                memory_type_index = @intCast(i);
            }
        }
        std.debug.assert(best_score != -999999);

        var image = try allocator.ctx.image_pool.create(allocator.ctx.gpa);
        errdefer allocator.ctx.image_pool.destroy(image);

        image.image = vk_image;
        image.size = create_info.size;
        image.mip_levels = create_info.mip_levels;
        image.format = vulkanFormat(create_info.format);

        if (dedicated_memreq.requires_dedicated_allocation == .true or
            (dedicated_memreq.prefers_dedicated_allocation == .true and
                create_info.usage.attachment == true) or
            image_memreq.memory_requirements.size > Slab.slab_size / 2)
        {
            // dedicated allocation
            const dedicated_info: vk.MemoryDedicatedAllocateInfo = .{
                .image = vk_image,
            };
            const alloc_flags: vk.MemoryAllocateFlagsInfo = .{
                .device_mask = 0,
                .p_next = &dedicated_info,
            };
            const memory = try allocator.ctx.device.allocateMemory(&.{
                .allocation_size = image_memreq.memory_requirements.size,
                .memory_type_index = memory_type_index,
                .p_next = &alloc_flags,
            }, null);
            errdefer allocator.ctx.device.freeMemory(memory, null);
            try allocator.ctx.device.bindImageMemory(vk_image, memory, 0);

            image.memory = .{ .dedicated = memory };
        } else {
            // slab allocation
            const size = if (image_memreq.memory_requirements.alignment <= Slab.granularity)
                image_memreq.memory_requirements.size
            else
                image_memreq.memory_requirements.size + image_memreq.memory_requirements.alignment;
            const suballoc = try allocator.suballocate(memory_type_index, size);
            try allocator.ctx.device.bindImageMemory(
                vk_image,
                suballoc.slab.memory,
                std.mem.alignForward(
                    u32,
                    suballoc.allocation.offset,
                    @intCast(image_memreq.memory_requirements.alignment),
                ),
            );
            image.memory = .{ .slab = .{
                .allocation = suballoc.allocation,
                .slab = suballoc.slab,
            } };
        }

        image.layout = .undefined;
        image.writer = .{};
        image.readers = .{};

        const default_view_info: vk.ImageViewCreateInfo = .{
            .image = vk_image,
            .view_type = vulkanImageViewType(create_info.texture_type),
            .format = vulkanFormat(create_info.format),
            .components = .{ .r = .identity, .g = .identity, .b = .identity, .a = .identity },
            .subresource_range = .{
                .base_mip_level = 0,
                .level_count = create_info.mip_levels,
                .base_array_layer = 0,
                .layer_count = create_info.size[2],
                .aspect_mask = switch (create_info.format) {
                    .s8_uint => .{ .stencil = true },
                    .d16_unorm,
                    .d24_unorm_s8_uint,
                    .d32_sfloat,
                    .d32_sfloat_s8_uint,
                    => .{ .depth = true },
                    else => .{ .color = true },
                },
            },
        };
        const default_vk_view = try allocator.ctx.device.createImageView(&default_view_info, null);
        errdefer allocator.ctx.device.destroyImageView(default_vk_view, null);

        const default_view_handle = try allocator.ctx.view_pool.acquire();
        errdefer allocator.ctx.view_pool.release(default_view_handle);

        const default_view = allocator.ctx.view_pool.get(default_view_handle);

        default_view.* = .{
            .view = default_vk_view,
            .image = image,
        };
        const descriptor_image_info: vk.DescriptorImageInfo = .{
            .sampler = .null,
            .image_view = default_vk_view,
            .image_layout = .shader_read_only_optimal,
        };
        const write_descriptor_set: vk.WriteDescriptorSet = .{
            .dst_set = allocator.ctx.descriptor_set,
            .dst_binding = 0,
            .dst_array_element = default_view_handle.addr(),
            .descriptor_count = 1,
            .descriptor_type = .sampled_image,
            .p_image_info = @ptrCast(&descriptor_image_info),
        };
        allocator.ctx.device.updateDescriptorSets(&.{write_descriptor_set}, null);

        allocator.counter += 1;
        errdefer allocator.counter -= 1;
        try allocator.queue.ensureUnusedCapacity(allocator.ctx.gpa, allocator.counter);

        // TODO create the other views
        std.debug.assert(out_views.len == 0);

        return @fromBackingInt(@backingInt(default_view_handle));
    }

    /// semaphore_value should be the value when the final use is done
    fn queueDestroy(allocator: *TextureAllocator, texture_handle: rhi.Texture, semaphore_value: u64) void {
        allocator.queue.appendAssumeCapacity(.{
            .semaphore_value = semaphore_value,
            .texture_handle = texture_handle,
        });
        allocator.counter -= 1;
    }

    fn sweep(allocator: *TextureAllocator, semaphore_value: u64) void {
        var i = allocator.queue.items.len;
        while (i > 0) {
            if (semaphore_value >= allocator.queue.items[i - 1].semaphore_value) {
                const texture_handle = allocator.queue.items[i - 1].texture_handle;
                const view = allocator.ctx.view_pool.get(texture_handle.view());
                switch (view.image.memory) {
                    .slab => |suballoc| {
                        suballoc.slab.allocator.free(suballoc.allocation);
                    },
                    .dedicated => |memory| {
                        allocator.ctx.device.freeMemory(memory, null);
                    },
                }
                // TODO non-default views (linked list maybe?)
                allocator.ctx.device.destroyImageView(view.view, null);
                allocator.ctx.device.destroyImage(view.image.image, null);
                allocator.ctx.image_pool.destroy(view.image);
                allocator.ctx.view_pool.release(texture_handle.view());
                _ = allocator.queue.swapRemove(i - 1);
            }
            i -= 1;
        }
    }

    fn suballocate(allocator: *TextureAllocator, memory_type_index: u32, size: u64) !struct {
        allocation: OffsetAllocation,
        slab: *Slab,
    } {
        const granule_size: u32 = @intCast((size + Slab.granularity - 1) / Slab.granularity);

        for (allocator.slabs.items) |*slab| {
            if (slab.memory_type_index != memory_type_index) continue;
            const allocation = slab.allocator.allocate(granule_size) catch continue;
            return .{
                .allocation = allocation,
                .slab = slab,
            };
        }

        // no allocation possible with extant slabs, make a new one
        const alloc_flags: vk.MemoryAllocateFlagsInfo = .{
            .flags = .{},
            .device_mask = 0,
        };
        const memory = try allocator.ctx.device.allocateMemory(&.{
            .allocation_size = Slab.slab_size,
            .memory_type_index = memory_type_index,
            .p_next = &alloc_flags,
        }, null);
        errdefer allocator.ctx.device.freeMemory(memory, null);

        const slab = try allocator.slabs.addOne(allocator.ctx.gpa);
        errdefer _ = allocator.slabs.pop();
        slab.* = .{
            .memory_type_index = memory_type_index,
            .memory = memory,
            .allocator = try .init(
                allocator.ctx.gpa,
                Slab.slab_size / Slab.granularity,
                Slab.slab_size / Slab.granularity,
            ),
        };

        const allocation = try slab.allocator.allocate(granule_size);
        return .{
            .slab = slab,
            .allocation = allocation,
        };
    }
};

const StagingAllocator = struct {
    const min_granularity = 64;

    ctx: *Context,
    granularity: usize,
    memory: vk.DeviceMemory,
    mapped_memory: []u8,
    buffer: vk.Buffer,
    allocator: OffsetAllocator,
    allocations: []OffsetAllocation,

    fn init(ctx: *Context, usage: rhi.StagingAllocatorUsage) !StagingAllocator {
        const granularity = @max(
            switch (usage) {
                .upload => 1,
                .download => ctx.physical_device_properties.limits.non_coherent_atom_size,
            },
            ctx.physical_device_properties.limits.optimal_buffer_copy_offset_alignment,
            min_granularity,
        );
        const size = switch (usage) {
            .upload => ctx.config.upload_staging_size,
            .download => ctx.config.download_staging_size,
        };
        const granule_size: u32 = @intCast((size + granularity - 1) / granularity);

        const buffer = try ctx.device.createBuffer(&.{
            .size = size,
            .usage = .{
                .transfer_src = usage == .upload,
                .transfer_dst = usage == .download,
            },
            .sharing_mode = .exclusive,
            .p_queue_family_indices = @ptrCast(&ctx.graphics_queue.family),
            .queue_family_index_count = 1,
        }, null);
        errdefer ctx.device.destroyBuffer(buffer, null);

        if (ctx.config.enable_debug) {
            try ctx.device.setDebugUtilsObjectNameEXT(&.{
                .object_type = .buffer,
                .object_handle = @backingInt(buffer),
                .p_object_name = switch (usage) {
                    .upload => "UPLOAD_STAGING_BUFFER",
                    .download => "DOWNLOAD_STAGING_BUFFER",
                },
            });
        }

        var buffer_memreq = ctx.device.getBufferMemoryRequirements(buffer);
        buffer_memreq.alignment = @max(buffer_memreq.alignment, granularity);

        var memory_type_index: u32 = undefined;
        var best_score: i32 = -999999;

        const memory_types = ctx.physical_device_memory_properties.memory_types;
        const memory_type_count = ctx.physical_device_memory_properties.memory_type_count;
        for (memory_types[0..memory_type_count], 0..) |memory_type, i| {
            // hard requirements
            if (buffer_memreq.memory_type_bits &
                (@as(u32, 1) << @intCast(i)) == 0) continue;
            if (!memory_type.property_flags.host_visible) continue;
            if (usage == .upload and !memory_type.property_flags.host_coherent) continue;
            // soft requirements
            var score: i32 = 0;
            if (memory_type.property_flags.device_local) score -= 1;
            if (usage == .download and memory_type.property_flags.host_coherent) score += 2;
            if (usage == .download and memory_type.property_flags.host_cached) score += 4;
            if (score > best_score) {
                best_score = score;
                memory_type_index = @intCast(i);
            }
        }
        if (best_score == -999999) {
            log.err("{} StagingAllocator memory type unsupported", .{usage});
            return error.Unsupported;
        }

        const memory = try ctx.device.allocateMemory(&.{
            .allocation_size = size,
            .memory_type_index = memory_type_index,
        }, null);
        errdefer ctx.device.freeMemory(memory, null);

        try ctx.device.bindBufferMemory(buffer, memory, 0);
        const buffer_ptr: [*]u8 = @ptrCast((try ctx.device.mapMemory(memory, 0, size, .{})).?);

        const allocations = try ctx.gpa.alloc(OffsetAllocation, granule_size);
        errdefer ctx.gpa.free(allocations);

        return .{
            .ctx = ctx,
            .mapped_memory = buffer_ptr[0..size],
            .memory = memory,
            .buffer = buffer,
            .allocator = try .init(
                ctx.gpa,
                @intCast(size / granularity),
                @intCast(size / granularity),
            ),
            .allocations = allocations,
            .granularity = granularity,
        };
    }

    fn deinit(allocator: *StagingAllocator) void {
        allocator.ctx.device.destroyBuffer(allocator.buffer, null);
        allocator.ctx.device.freeMemory(allocator.memory, null);
        allocator.allocator.deinit(allocator.ctx.gpa);
        allocator.ctx.gpa.free(allocator.allocations);
        allocator.* = undefined;
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const allocator: *StagingAllocator = @ptrCast(@alignCast(ctx));
        _ = ret_addr;

        const granule_size: u32 = @intCast((len + allocator.granularity - 1) / allocator.granularity);

        if (alignment.toByteUnits() > allocator.granularity) {
            log.info("TODO: implement large alignment", .{});
            return null;
        }
        const allocation = allocator.allocator.allocate(granule_size) catch return null;
        const slot = allocation.offset;
        allocator.allocations[slot] = allocation;

        return allocator.mapped_memory[allocation.offset * allocator.granularity .. allocation.offset * allocator.granularity + len].ptr;
    }

    fn resize(
        ctx: *anyopaque,
        memory: []u8,
        alignment: std.mem.Alignment,
        new_len: usize,
        ret_addr: usize,
    ) bool {
        const allocator: *StagingAllocator = @ptrCast(@alignCast(ctx));
        _ = allocator;
        _ = memory;
        _ = alignment;
        _ = new_len;
        _ = ret_addr;
        log.info("TODO: implement resize", .{});
        return false;
    }

    fn remap(
        ctx: *anyopaque,
        memory: []u8,
        alignment: std.mem.Alignment,
        new_len: usize,
        ret_addr: usize,
    ) ?[*]u8 {
        const allocator: *StagingAllocator = @ptrCast(@alignCast(ctx));
        _ = allocator;
        _ = memory;
        _ = alignment;
        _ = new_len;
        _ = ret_addr;
        log.info("TODO: implement remap", .{});
        return null;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const allocator: *StagingAllocator = @ptrCast(@alignCast(ctx));
        const allocation = allocator.allocations[
            (@intFromPtr(memory.ptr) - @intFromPtr(allocator.mapped_memory.ptr)) / allocator.granularity
        ];
        allocator.allocator.free(allocation);

        _ = alignment;
        _ = ret_addr;
    }
};

const StreamingAllocator = struct {
    const granularity = 64;

    const Allocation = struct {
        mapped_memory: []u8,
        device_address: u64,
    };

    const Deferred = struct {
        semaphore_value: u64,
        allocation: OffsetAllocation,
    };

    ctx: *Context,
    memory: vk.DeviceMemory,
    mapped_memory: []u8,
    buffer: vk.Buffer,
    allocator: OffsetAllocator,
    queue: std.ArrayList(Deferred),
    counter: usize,
    device_address: u64,
    allocations: []OffsetAllocation,

    // actually, this allocator is more complicated than this
    // the usage side needs to know both device addresses and mapped memory
    // so we should define an object like that to return
    // and we should store allocations like in the staging allocators

    fn init(ctx: *Context) !StreamingAllocator {
        const size = ctx.config.tmp_size;
        const granule_size: u32 = @intCast((size + granularity - 1) / granularity);

        const buffer = try ctx.device.createBuffer(&.{
            .size = size,
            .usage = .{
                .transfer_src = true,
                .transfer_dst = true,
                .storage_buffer = true,
                .index_buffer = true,
                .indirect_buffer = true,
                .shader_device_address = true,
            },
            .sharing_mode = .exclusive,
            .p_queue_family_indices = @ptrCast(&ctx.graphics_queue.family),
            .queue_family_index_count = 1,
        }, null);
        errdefer ctx.device.destroyBuffer(buffer, null);

        if (ctx.config.enable_debug) {
            try ctx.device.setDebugUtilsObjectNameEXT(&.{
                .object_type = .buffer,
                .object_handle = @backingInt(buffer),
                .p_object_name = "TMP_BUFFER",
            });
        }

        var buffer_memreq = ctx.device.getBufferMemoryRequirements(buffer);
        buffer_memreq.alignment = @max(buffer_memreq.alignment, granularity);

        var memory_type_index: u32 = undefined;
        var best_score: i32 = -999999;

        const memory_types = ctx.physical_device_memory_properties.memory_types;
        const memory_type_count = ctx.physical_device_memory_properties.memory_type_count;
        for (memory_types[0..memory_type_count], 0..) |memory_type, i| {
            // hard requirements
            if (buffer_memreq.memory_type_bits &
                (@as(u32, 1) << @intCast(i)) == 0) continue;
            if (!memory_type.property_flags.host_visible) continue;
            if (!memory_type.property_flags.host_coherent) continue;
            // soft requirements
            var score: i32 = 0;
            if (memory_type.property_flags.device_local) score += 1;
            if (score > best_score) {
                best_score = score;
                memory_type_index = @intCast(i);
            }
        }
        if (best_score == -999999) {
            log.err("StreamingAllocator memory type unsupported", .{});
            return error.Unsupported;
        }

        const alloc_flags: vk.MemoryAllocateFlagsInfo = .{
            .device_mask = 0,
            .flags = .{
                .device_address = true,
                .device_address_capture_replay = ctx.config.enable_debug,
            },
        };
        const memory = try ctx.device.allocateMemory(&.{
            .allocation_size = size,
            .memory_type_index = memory_type_index,
            .p_next = &alloc_flags,
        }, null);
        errdefer ctx.device.freeMemory(memory, null);

        try ctx.device.bindBufferMemory(buffer, memory, 0);
        const buffer_ptr: [*]u8 = @ptrCast((try ctx.device.mapMemory(memory, 0, size, .{})).?);

        const device_address = ctx.device.getBufferDeviceAddress(&.{
            .buffer = buffer,
        });

        const allocations = try ctx.gpa.alloc(OffsetAllocation, granule_size);
        errdefer ctx.gpa.free(allocations);

        return .{
            .ctx = ctx,
            .memory = memory,
            .mapped_memory = buffer_ptr[0..size],
            .buffer = buffer,
            .allocator = try .init(
                ctx.gpa,
                @intCast(size / granularity),
                @intCast(size / granularity),
            ),
            .queue = .empty,
            .counter = 0,
            .device_address = device_address,
            .allocations = allocations,
        };
    }

    fn deinit(allocator: *StreamingAllocator) void {
        allocator.ctx.device.destroyBuffer(allocator.buffer, null);
        allocator.ctx.device.freeMemory(allocator.memory, null);
        allocator.allocator.deinit(allocator.ctx.gpa);
        allocator.queue.deinit(allocator.ctx.gpa);
        allocator.ctx.gpa.free(allocator.allocations);
        allocator.* = undefined;
    }

    fn allocate(allocator: *StreamingAllocator, size: usize) !Allocation {
        try allocator.queue.ensureUnusedCapacity(allocator.ctx.gpa, allocator.counter + 1);
        const granule_size: u32 = @intCast((size + granularity - 1) / granularity);
        const allocation = try allocator.allocator.allocate(granule_size);
        allocator.counter += 1;
        const slot = allocation.offset;
        allocator.allocations[slot] = allocation;
        const offset = allocation.offset * granularity;
        return .{
            .device_address = allocator.device_address + offset,
            .mapped_memory = allocator.mapped_memory[offset .. offset + size],
        };
    }

    /// semaphore_value should be the value when the final use is done
    fn queueFree(allocator: *StreamingAllocator, allocation: Allocation, semaphore_value: u64) void {
        const offset_allocation = allocator.allocations[
            (@intFromPtr(allocation.mapped_memory.ptr) -
                @intFromPtr(allocator.mapped_memory.ptr)) / allocator.granularity
        ];
        allocator.queue.appendAssumeCapacity(.{
            .semaphore_value = semaphore_value,
            .allocation = offset_allocation,
        });
        allocator.counter -= 1;
    }

    /// semaphore_value should be the current value of the semaphore
    fn sweep(allocator: *StreamingAllocator, semaphore_value: u64) void {
        var i = allocator.queue.items.len;
        while (i > 0) {
            if (semaphore_value >= allocator.queue.items[i - 1].semaphore_value) {
                const allocation = allocator.queue.items[i - 1].allocation;
                allocator.allocator.free(allocation);
                _ = allocator.queue.swapRemove(i - 1);
            }
            i -= 1;
        }
    }
};

/// object pool that doesn't release items until their semaphore has passed
fn Depot(comptime T: type) type {
    return struct {
        const Self = @This();

        const Node = struct {
            data: T,
            semaphore_value: u64,
        };

        gpa: std.mem.Allocator,
        data: std.ArrayList(Node),
        capacity: usize,

        fn init(gpa: std.mem.Allocator) Self {
            return .{
                .gpa = gpa,
                .data = .empty,
                .capacity = 0,
            };
        }

        fn deinit(depot: *Self) void {
            depot.data.deinit(depot.gpa);
            depot.* = undefined;
        }

        fn addCapacity(depot: *Self) !void {
            try depot.data.ensureTotalCapacity(depot.gpa, depot.capacity + 1);
            depot.capacity += 1;
        }

        /// semaphore value when the data will be safe to use again
        fn pushAssumeCapacity(depot: *Self, data: T, semaphore_value: u64) void {
            depot.data.appendAssumeCapacity(.{
                .data = data,
                .semaphore_value = semaphore_value,
            });
        }

        /// current semaphore value
        fn pop(depot: *Self, semaphore_value: u64) ?T {
            for (depot.data.items, 0..) |data, i| {
                if (data.semaphore_value > semaphore_value) continue;
                return depot.data.swapRemove(i).data;
            }
            return null;
        }

        fn debugPrint(depot: *Self) void {
            std.debug.print("Depot <{s}> [ ", .{@typeName(T)});

            for (depot.data.items) |item| {
                std.debug.print("{} ", .{item});
            }
            std.debug.print("]\n", .{});
        }
    };
}

fn vulkanImageType(texture_type: rhi.TextureType) vk.ImageType {
    return switch (texture_type) {
        .texture_2d => .@"2d",
        .texture_3d => .@"3d",
        .texture_cube => .@"2d",
        .texture_2d_array => .@"2d",
        .texture_cube_array => .@"2d",
    };
}

fn vulkanImageViewType(texture_view_type: anytype) vk.ImageViewType {
    const T = @TypeOf(texture_view_type);
    if (T == rhi.TextureType) {
        return switch (texture_view_type) {
            .texture_2d => .@"2d",
            .texture_3d => .@"3d",
            .texture_cube => .cube,
            .texture_2d_array => .@"2d_array",
            .texture_cube_array => .cube_array,
        };
    }
    if (T == rhi.ViewType) {
        return switch (texture_view_type) {
            .view_2d => .@"2d",
            .view_3d => .@"3d",
            .view_cube => .cube,
            .view_2d_array => .@"2d_array",
            .view_cube_array => .cube_array,
        };
    }
    @compileError("vulkanImageViewType takes either an rhi.TextureType or an rhi.ViewType");
}

fn vulkanFormat(format: rhi.Format) vk.Format {
    return switch (format) {
        .r8g8b8a8_unorm => .r8g8b8a8_unorm,
        .r8g8b8a8_srgb => .r8g8b8a8_srgb,
        .r16g16b16a16_sfloat => .r16g16b16a16_sfloat,
        .r32_uint => .r32_uint,
        .s8_uint => .s8_uint,
        .d16_unorm => .d16_unorm,
        .d24_unorm_s8_uint => .d24_unorm_s8_uint,
        .d32_sfloat => .d32_sfloat,
        .d32_sfloat_s8_uint => .d32_sfloat_s8_uint,
    };
}

fn vulkanSampleCount(sample_count: rhi.SampleCount) vk.SampleCountFlags {
    return .{
        .@"1" = sample_count == .count_1,
        .@"2" = sample_count == .count_2,
        .@"4" = sample_count == .count_4,
        .@"8" = sample_count == .count_8,
        .@"16" = sample_count == .count_16,
    };
}

fn vulkanStage(stage: rhi.ShaderStage) vk.ShaderStageFlags {
    return switch (stage) {
        .vertex => .{ .vertex = true },
        .fragment => .{ .fragment = true },
        .compute => .{ .compute = true },
    };
}

fn vulkanColorWriteMask(mask: rhi.ColorWriteMask) vk.ColorComponentFlags {
    return .{
        .r = mask.r,
        .g = mask.g,
        .b = mask.b,
        .a = mask.a,
    };
}

fn vulkanBlendFactor(blend_factor: rhi.BlendFactor) vk.BlendFactor {
    return switch (blend_factor) {
        .zero => .zero,
        .one => .one,
        .src_color => .src_color,
        .one_minus_src_color => .one_minus_src_color,
        .dst_color => .dst_color,
        .one_minus_dst_color => .one_minus_dst_color,
        .src_alpha => .src_alpha,
        .one_minus_src_alpha => .one_minus_src_alpha,
        .dst_alpha => .dst_alpha,
        .one_minus_dst_alpha => .one_minus_dst_alpha,
        .constant_color => .constant_color,
        .one_minus_constant_color => .one_minus_constant_color,
        .constant_alpha => .constant_alpha,
        .one_minus_constant_alpha => .one_minus_constant_alpha,
        .src_alpha_saturate => .src_alpha_saturate,
    };
}

fn vulkanBlendOp(blend_op: rhi.BlendOp) vk.BlendOp {
    return switch (blend_op) {
        .add => .add,
        .subtract => .subtract,
        .reverse_subtract => .reverse_subtract,
        .min => .min,
        .max => .max,
    };
}

fn vulkanPolygonMode(polygon_mode: rhi.PolygonMode) vk.PolygonMode {
    return switch (polygon_mode) {
        .fill => .fill,
        .line => .line,
        .point => .point,
    };
}

fn vulkanLoadOp(load_op: rhi.LoadOp) vk.AttachmentLoadOp {
    return switch (load_op) {
        .load => .load,
        .clear => .clear,
        .dont_care => .dont_care,
    };
}

fn vulkanStoreOp(store_op: rhi.StoreOp) vk.AttachmentStoreOp {
    return switch (store_op) {
        .store => .store,
        .dont_care => .dont_care,
        .none => .none,
    };
}

fn vulkanClearValue(clear_value: rhi.ClearValue) vk.ClearValue {
    return switch (clear_value) {
        .color => |color| switch (color) {
            .float => |float| .{ .color = .{ .float_32 = float } },
            .int => |int| .{ .color = .{ .int_32 = int } },
            .uint => |uint| .{ .color = .{ .uint_32 = uint } },
        },
        .depth_stencil => |depth_stencil| .{ .depth_stencil = .{
            .depth = depth_stencil.depth,
            .stencil = depth_stencil.stencil,
        } },
    };
}

fn vulkanFilter(filter: rhi.Filter) vk.Filter {
    return switch (filter) {
        .linear => .linear,
        .nearest => .nearest,
    };
}

fn vulkanMipmapMode(filter: rhi.Filter) vk.SamplerMipmapMode {
    return switch (filter) {
        .linear => .linear,
        .nearest => .nearest,
    };
}

fn vulkanSamplerAddressMode(address_mode: rhi.AddressMode) vk.SamplerAddressMode {
    return switch (address_mode) {
        .clamp_to_edge => .clamp_to_edge,
        .mirrored_repeat => .mirrored_repeat,
        .repeat => .repeat,
    };
}

fn vulkanViewport(viewport: rhi.Viewport) vk.Viewport {
    return .{
        .x = viewport.x,
        .y = viewport.y,
        .width = viewport.width,
        .height = viewport.height,
        .min_depth = viewport.min_depth,
        .max_depth = viewport.max_depth,
    };
}

fn vulkanScissor(scissor: rhi.Scissor) vk.Rect2D {
    return .{
        .offset = .{ .x = scissor.x, .y = scissor.y },
        .extent = .{ .width = scissor.width, .height = scissor.height },
    };
}

fn vulkanPrimitiveTopology(primitive_topology: rhi.PrimitiveTopology) vk.PrimitiveTopology {
    return switch (primitive_topology) {
        .point_list => .point_list,
        .line_list => .line_list,
        .line_strip => .line_strip,
        .triangle_list => .triangle_list,
        .triangle_strip => .triangle_strip,
        .triangle_fan => .triangle_fan,
    };
}

fn vulkanCullMode(cull_mode: rhi.CullMode) vk.CullModeFlags {
    return .{
        .front = cull_mode.front,
        .back = cull_mode.back,
    };
}

fn vulkanFrontFace(front_face: rhi.FrontFace) vk.FrontFace {
    return switch (front_face) {
        .clockwise => .clockwise,
        .counter_clockwise => .counter_clockwise,
    };
}

fn vulkanCompareOp(compare_op: rhi.CompareOp) vk.CompareOp {
    return switch (compare_op) {
        .never => .never,
        .less => .less,
        .equal => .equal,
        .less_or_equal => .less_or_equal,
        .greater => .greater,
        .not_equal => .not_equal,
        .greater_or_equal => .greater_or_equal,
        .always => .always,
    };
}

fn vulkanStencilOp(stencil_op: rhi.StencilOp) vk.StencilOp {
    return switch (stencil_op) {
        .keep => .keep,
        .zero => .zero,
        .replace => .replace,
        .increment_and_clamp => .increment_and_clamp,
        .decrement_and_clamp => .decrement_and_clamp,
        .invert => .invert,
        .increment_and_wrap => .increment_and_wrap,
        .decrement_and_wrap => .decrement_and_wrap,
    };
}

fn vulkanStencilOpState(stencil_op_state: rhi.StencilOpState) vk.StencilOpState {
    return .{
        .fail_op = vulkanStencilOp(stencil_op_state.fail_op),
        .pass_op = vulkanStencilOp(stencil_op_state.pass_op),
        .depth_fail_op = vulkanStencilOp(stencil_op_state.depth_fail_op),
        .compare_op = vulkanCompareOp(stencil_op_state.compare_op),
        .compare_mask = stencil_op_state.compare_mask,
        .write_mask = stencil_op_state.write_mask,
        .reference = stencil_op_state.reference,
    };
}

fn asContextError(e: anyerror) rhi.Context.Error {
    log.debug("Remapped error: {}", .{e});
    return switch (e) {
        error.Platform => error.Platform,
        error.OutOfHostMemory => error.OutOfMemory,
        error.OutOfDeviceMemory => error.OutOfDeviceMemory,
        error.Unknown => error.Unknown,
        error.DeviceLost => error.DeviceLost,
        error.SurfaceLostKHR => return error.Platform,
        error.FullScreenExclusiveModeLostEXT => return error.Platform,
        error.InvalidShaderNV => return error.Invalid,
        else => {
            log.warn("FIXME: {} is unmappedin asContexError", .{e});
            return error.Unknown;
        },
    };
}
