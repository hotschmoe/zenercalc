// wgpu-native Renderer -- instance, surface, adapter, device, render pass.
// Follows the same @cImport pattern as trident/src/gpu/backend.zig.

const std = @import("std");
const win32 = @import("win32.zig");

pub const c = @cImport({
    @cInclude("webgpu.h");
    @cInclude("wgpu.h");
});

pub const Renderer = struct {
    instance: c.WGPUInstance,
    surface: c.WGPUSurface,
    adapter: c.WGPUAdapter,
    device: c.WGPUDevice,
    queue: c.WGPUQueue,
    surface_format: c.WGPUTextureFormat,
    width: u32,
    height: u32,

    pub fn init(hwnd: win32.HWND, hinstance: win32.HINSTANCE, width: u32, height: u32) !Renderer {
        const instance = c.wgpuCreateInstance(null) orelse return error.WgpuInstanceFailed;
        errdefer c.wgpuInstanceRelease(instance);

        const surface = createSurface(instance, hwnd, hinstance) orelse return error.WgpuSurfaceFailed;
        errdefer c.wgpuSurfaceRelease(surface);

        const adapter = requestAdapter(instance, surface) orelse return error.WgpuAdapterFailed;
        errdefer c.wgpuAdapterRelease(adapter);

        printAdapterInfo(adapter);

        const device = requestDevice(adapter) orelse return error.WgpuDeviceFailed;
        errdefer c.wgpuDeviceRelease(device);

        const queue = c.wgpuDeviceGetQueue(device);

        var caps: c.WGPUSurfaceCapabilities = std.mem.zeroes(c.WGPUSurfaceCapabilities);
        _ = c.wgpuSurfaceGetCapabilities(surface, adapter, &caps);
        defer c.wgpuSurfaceCapabilitiesFreeMembers(caps);

        const surface_format = caps.formats[0];
        configureSurface(surface, device, surface_format, width, height);

        std.debug.print("  surface: configured ({d}x{d})\n", .{ width, height });

        return .{
            .instance = instance,
            .surface = surface,
            .adapter = adapter,
            .device = device,
            .queue = queue,
            .surface_format = surface_format,
            .width = width,
            .height = height,
        };
    }

    pub fn resize(self: *Renderer, width: u32, height: u32) void {
        if (width == 0 or height == 0) return;
        if (width == self.width and height == self.height) return;
        self.width = width;
        self.height = height;
        configureSurface(self.surface, self.device, self.surface_format, width, height);
    }

    pub fn render(self: *Renderer) void {
        if (self.width == 0 or self.height == 0) return;

        var surface_texture: c.WGPUSurfaceTexture = std.mem.zeroes(c.WGPUSurfaceTexture);
        c.wgpuSurfaceGetCurrentTexture(self.surface, &surface_texture);
        const ok = surface_texture.status == c.WGPUSurfaceGetCurrentTextureStatus_SuccessOptimal or
            surface_texture.status == c.WGPUSurfaceGetCurrentTextureStatus_SuccessSuboptimal;
        if (!ok) return;
        defer c.wgpuTextureRelease(surface_texture.texture);

        const view = c.wgpuTextureCreateView(surface_texture.texture, null) orelse return;
        defer c.wgpuTextureViewRelease(view);

        const encoder = c.wgpuDeviceCreateCommandEncoder(self.device, null) orelse return;

        // Steel blue -- structural engineering vibes
        var color_attachment = std.mem.zeroes(c.WGPURenderPassColorAttachment);
        color_attachment.view = view;
        color_attachment.loadOp = c.WGPULoadOp_Clear;
        color_attachment.storeOp = c.WGPUStoreOp_Store;
        color_attachment.clearValue = .{ .r = 0.18, .g = 0.30, .b = 0.47, .a = 1.0 };
        color_attachment.depthSlice = 0xFFFFFFFF; // WGPU_DEPTH_SLICE_UNDEFINED

        var render_pass_desc = std.mem.zeroes(c.WGPURenderPassDescriptor);
        render_pass_desc.colorAttachmentCount = 1;
        render_pass_desc.colorAttachments = &color_attachment;

        const pass = c.wgpuCommandEncoderBeginRenderPass(encoder, &render_pass_desc) orelse {
            c.wgpuCommandEncoderRelease(encoder);
            return;
        };
        c.wgpuRenderPassEncoderEnd(pass);
        c.wgpuRenderPassEncoderRelease(pass);

        const command = c.wgpuCommandEncoderFinish(encoder, null);
        c.wgpuCommandEncoderRelease(encoder);

        c.wgpuQueueSubmit(self.queue, 1, &command);
        c.wgpuCommandBufferRelease(command);

        _ = c.wgpuSurfacePresent(self.surface);
    }

    pub fn deinit(self: *Renderer) void {
        c.wgpuQueueRelease(self.queue);
        c.wgpuDeviceRelease(self.device);
        c.wgpuAdapterRelease(self.adapter);
        c.wgpuSurfaceRelease(self.surface);
        c.wgpuInstanceRelease(self.instance);
    }
};

// --- Internal helpers ---

fn createSurface(instance: c.WGPUInstance, hwnd: win32.HWND, hinstance: win32.HINSTANCE) ?c.WGPUSurface {
    var source = std.mem.zeroes(c.WGPUSurfaceSourceWindowsHWND);
    source.chain.sType = c.WGPUSType_SurfaceSourceWindowsHWND;
    source.hinstance = @ptrCast(hinstance);
    source.hwnd = @ptrCast(hwnd);

    var desc = std.mem.zeroes(c.WGPUSurfaceDescriptor);
    desc.nextInChain = @ptrCast(&source);
    return c.wgpuInstanceCreateSurface(instance, &desc);
}

fn requestAdapter(instance: c.WGPUInstance, surface: c.WGPUSurface) ?c.WGPUAdapter {
    var result: ?c.WGPUAdapter = null;
    var opts = std.mem.zeroes(c.WGPURequestAdapterOptions);
    opts.compatibleSurface = surface;
    opts.powerPreference = c.WGPUPowerPreference_HighPerformance;

    _ = c.wgpuInstanceRequestAdapter(instance, &opts, .{
        .mode = c.WGPUCallbackMode_AllowSpontaneous,
        .callback = &adapterCallback,
        .userdata1 = @ptrCast(&result),
    });
    return result;
}

fn adapterCallback(
    status: c.WGPURequestAdapterStatus,
    adapter: c.WGPUAdapter,
    _: c.WGPUStringView,
    userdata1: ?*anyopaque,
    _: ?*anyopaque,
) callconv(.c) void {
    if (status == c.WGPURequestAdapterStatus_Success) {
        const ptr: *?c.WGPUAdapter = @ptrCast(@alignCast(userdata1));
        ptr.* = adapter;
    }
}

fn requestDevice(adapter: c.WGPUAdapter) ?c.WGPUDevice {
    var result: ?c.WGPUDevice = null;
    var desc = std.mem.zeroes(c.WGPUDeviceDescriptor);
    desc.deviceLostCallbackInfo = .{
        .mode = c.WGPUCallbackMode_AllowSpontaneous,
        .callback = &deviceLostCallback,
    };
    desc.uncapturedErrorCallbackInfo = .{
        .callback = &uncapturedErrorCallback,
    };

    _ = c.wgpuAdapterRequestDevice(adapter, &desc, .{
        .mode = c.WGPUCallbackMode_AllowSpontaneous,
        .callback = &deviceCallback,
        .userdata1 = @ptrCast(&result),
    });
    return result;
}

fn deviceCallback(
    status: c.WGPURequestDeviceStatus,
    device: c.WGPUDevice,
    _: c.WGPUStringView,
    userdata1: ?*anyopaque,
    _: ?*anyopaque,
) callconv(.c) void {
    if (status == c.WGPURequestDeviceStatus_Success) {
        const ptr: *?c.WGPUDevice = @ptrCast(@alignCast(userdata1));
        ptr.* = device;
    }
}

fn deviceLostCallback(
    _: [*c]const c.WGPUDevice,
    reason: c.WGPUDeviceLostReason,
    message: c.WGPUStringView,
    _: ?*anyopaque,
    _: ?*anyopaque,
) callconv(.c) void {
    std.debug.print("[GPU] device lost (reason={d}): ", .{reason});
    printStringView(message);
}

fn uncapturedErrorCallback(
    _: [*c]const c.WGPUDevice,
    err_type: c.WGPUErrorType,
    message: c.WGPUStringView,
    _: ?*anyopaque,
    _: ?*anyopaque,
) callconv(.c) void {
    std.debug.print("[GPU] error (type={d}): ", .{err_type});
    printStringView(message);
}

fn configureSurface(surface: c.WGPUSurface, device: c.WGPUDevice, format: c.WGPUTextureFormat, width: u32, height: u32) void {
    var config = std.mem.zeroes(c.WGPUSurfaceConfiguration);
    config.device = device;
    config.format = format;
    config.usage = c.WGPUTextureUsage_RenderAttachment;
    config.width = width;
    config.height = height;
    config.presentMode = c.WGPUPresentMode_Fifo;
    config.alphaMode = c.WGPUCompositeAlphaMode_Auto;
    c.wgpuSurfaceConfigure(surface, &config);
}

fn printAdapterInfo(adapter: c.WGPUAdapter) void {
    var info: c.WGPUAdapterInfo = std.mem.zeroes(c.WGPUAdapterInfo);
    _ = c.wgpuAdapterGetInfo(adapter, &info);
    defer c.wgpuAdapterInfoFreeMembers(info);

    std.debug.print("  adapter: ", .{});
    printStringView(info.device);
    std.debug.print("  backend: {d} | type: {d}\n", .{ info.backendType, info.adapterType });
}

fn printStringView(sv: c.WGPUStringView) void {
    if (sv.data) |data| {
        if (sv.length > 0) {
            std.debug.print("{s}\n", .{data[0..sv.length]});
            return;
        }
    }
    std.debug.print("(unknown)\n", .{});
}
