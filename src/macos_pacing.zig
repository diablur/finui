const nano = @import("nanoui");
const ui = nano.ui;
const objc = nano.objc;

extern "c" const NSRunLoopCommonModes: objc.Object;
extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn CFRunLoopGetMain() *anyopaque;
extern "c" const kCFRunLoopCommonModes: *anyopaque;
extern "c" fn CFRunLoopAddObserver(loop: *anyopaque, observer: *anyopaque, mode: *anyopaque) void;
extern "c" fn CFRunLoopObserverInvalidate(observer: *anyopaque) void;
extern "c" fn CFRelease(object: *anyopaque) void;
const ObserverContext = extern struct {
    version: isize = 0,
    info: *anyopaque,
    retain: ?*anyopaque = null,
    release: ?*anyopaque = null,
    describe: ?*anyopaque = null,
};
extern "c" fn CFRunLoopObserverCreate(allocator: ?*anyopaque, activities: usize, repeats: u8, order: isize, perform: *const fn (*anyopaque, usize, *anyopaque) callconv(.c) void, ctx: *ObserverContext) *anyopaque;

/// One instance per native macOS window, retained by the caller through app.run().
pub const MacPacing = struct {
    view: objc.Object = undefined,
    observer: ?*anyopaque = null,
    idle_timer: ?objc.Object = null,
    previous_ctx: ?*anyopaque = null,
    previous: ?*const fn (?*anyopaque, *ui.Surface) bool = null,
    pointer_frame: bool = false,

    pub fn install(p: *MacPacing, s: *ui.Surface) void {
        // Surface.finishDestroy clears the view's Zig pointer. The runtime and
        // the application may have separate copies of NanoUI's token registry.
        p.* = .{ .view = objc.retain(s.nsview), .previous = s.after_frame, .previous_ctx = s.after_frame_ctx };
        // NanoUI would otherwise replace the link during a live resize.
        _ = setenv("NANOUI_RESIZE_SYNC", "0", 1);
        const cls = objc.defineClass(.{
            .name = "FinUIFrameClock",
            .methods = &.{
                .{ .name = "refresh:", .imp = @ptrCast(&refresh), .types = "v@:@" },
                .{ .name = "refreshIdle:", .imp = @ptrCast(&refreshIdle), .types = "v@:@" },
            },
        });
        const clock = objc.msg(objc.Object, cls, "new", .{});
        defer objc.release(clock);
        objc.setZig(clock, p);
        const link = objc.msg(objc.Object, s.nsview, "displayLinkWithTarget:selector:", .{ clock, objc.sel("refresh:") });
        s.stopLink();
        objc.msg(void, s.renderer.layer, "setDisplaySyncEnabled:", .{objc.NO});
        s.display_link = objc.retain(link);
        s.link_fps = -1;
        s.setRate(null);
        s.setPaced(true);
        const loop = objc.msg(objc.Object, objc.class("NSRunLoop"), "mainRunLoop", .{});
        objc.msg(void, link, "addToRunLoop:forMode:", .{ loop, NSRunLoopCommonModes });
        const timer = objc.msg(objc.Object, objc.class("NSTimer"), "timerWithTimeInterval:target:selector:userInfo:repeats:", .{
            @as(f64, 0.4), clock, objc.sel("refreshIdle:"), @as(?objc.Object, null), objc.YES,
        });
        p.idle_timer = objc.retain(timer);
        objc.msg(void, loop, "addTimer:forMode:", .{ timer, NSRunLoopCommonModes });
        s.after_frame = after;
        s.after_frame_ctx = p;

        var ctx = ObserverContext{ .info = p };
        const before_sources = 1 << 2;
        const before_waiting = 1 << 5;
        p.observer = CFRunLoopObserverCreate(null, before_sources | before_waiting, 1, 0, pending, &ctx);
        CFRunLoopAddObserver(CFRunLoopGetMain(), p.observer.?, kCFRunLoopCommonModes);
    }

    pub fn deinit(p: *MacPacing) void {
        if (p.idle_timer) |timer| {
            objc.msg(void, timer, "invalidate", .{});
            objc.release(timer);
            p.idle_timer = null;
        }
        if (p.observer) |observer| {
            CFRunLoopObserverInvalidate(observer);
            CFRelease(observer);
            if (objc.getZig(ui.Surface, p.view)) |s| {
                s.after_frame = p.previous;
                s.after_frame_ctx = p.previous_ctx;
                if (s.display_link) |link| {
                    objc.msg(void, link, "invalidate", .{});
                    objc.release(link);
                    s.display_link = null;
                }
            }
            objc.release(p.view);
            p.observer = null;
        }
    }

    fn refresh(clock: objc.Object, _: objc.SEL, link: objc.Object) callconv(.c) void {
        const p = objc.getZig(MacPacing, clock) orelse return;
        const s = objc.getZig(ui.Surface, p.view) orelse return;
        if (s.dead or s.in_frame) return;
        p.pointer_frame = false;
        const target = objc.msg(f64, link, "targetTimestamp", .{});
        s.wake.last_tick = ui.clock.now();
        const drawable = objc.msg(?objc.Object, s.renderer.layer, "nextDrawable", .{}) orelse return;
        s.renderer.given_drawable = drawable;
        defer s.renderer.given_drawable = null;
        s.frameAt(.link, target, objc.msg(f64, link, "duration", .{}));
    }

    // Reuse the last draw list in a static, focused window. Long gaps between
    // presents can otherwise delay the first key by several refreshes.
    fn refreshIdle(clock: objc.Object, _: objc.SEL, _: objc.Object) callconv(.c) void {
        const p = objc.getZig(MacPacing, clock) orelse return;
        const s = objc.getZig(ui.Surface, p.view) orelse return;
        if (s.paced or s.in_frame or !s.is_visible or s.ctx.live_resizing or !s.window.isFocused()) return;
        const now = ui.clock.now();
        if (now - s.last_present_target < 0.12) return;
        s.renderer.given_drawable = objc.msg(?objc.Object, s.renderer.layer, "nextDrawable", .{}) orelse return;
        defer s.renderer.given_drawable = null;
        s.redrawRetained(now, s.link_duration);
    }

    // Consume the newest pointer or window size before sleeping, at most once
    // between display callbacks. A stationary resize grip needs no extra frame.
    fn pending(_: *anyopaque, _: usize, raw: *anyopaque) callconv(.c) void {
        const p: *MacPacing = @ptrCast(@alignCast(raw));
        if (p.pointer_frame) return;
        const s = objc.getZig(ui.Surface, p.view) orelse return;
        if (!s.full_pending or s.in_frame or !s.is_visible) return;
        if (s.ctx.live_resizing and !s.geometry_changed) return;
        p.pointer_frame = true;
        s.frame();
    }

    // An input frame is already laid out. Keep it out of the next tick's queue.
    fn after(raw: ?*anyopaque, s: *ui.Surface) bool {
        const p: *MacPacing = @ptrCast(@alignCast(raw.?));
        if (s.frame_kind == .input and s.is_visible and (!s.ctx.live_resizing or s.geometry_changed) and s.renderer.given_drawable == null) {
            s.renderer.given_drawable = objc.msg(?objc.Object, s.renderer.layer, "nextDrawable", .{});
        }
        if (p.previous) |hook| return hook(p.previous_ctx, s);
        return false;
    }
};
