const std = @import("std");
const dvui = @import("dvui");
const catalog = @import("catalog.zig");
const fp = @import("flatpak.zig");
const api = &fp.api;
const linux = std.os.linux;

pub const root = "/var/lib/flatpak/appstream/flathub/x86_64/active/";

pub const Installed = struct { id: []const u8, name: []const u8, version: []const u8, ref: []const u8, size: u64, update: bool };
pub const Kind = enum { install, uninstall, update };
pub const Job = struct { kind: Kind, id: []const u8, ref: [:0]const u8 };
pub const Failure = struct { ref: []const u8, text: []const u8 };
pub const Phase = enum { loading, fetching, ready, failed };

pub const Work = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    win: *dvui.Window,
    mutex: std.c.pthread_mutex_t = .{},
    cond: std.c.pthread_cond_t = .{},

    phase: Phase = .loading,
    apps: []catalog.App = &.{},
    arenas: [2]std.heap.ArenaAllocator = undefined,
    side: usize = 0,
    installed: []Installed = &.{},
    updates: usize = 0,
    parts: usize = 0,
    checked: bool = false,
    check_failed: bool = false,
    version: u64 = 0,

    queue: std.ArrayList(Job) = .empty,
    current: ?Job = null,
    percent: std.atomic.Value(u32) = .init(0),
    cancel: ?*fp.Cancel = null,
    ops_done: f64 = 0,
    weight: f64 = 0,
    failures: std.ArrayList(Failure) = .empty,

    size_ref: ?[:0]const u8 = null,
    size_of: ?[:0]const u8 = null,
    size: ?[2]u64 = null,

    pub fn start(self: *Work) !void {
        for (&self.arenas) |*a| a.* = .init(self.gpa);
        (try std.Thread.spawn(.{}, open, .{self})).detach();
        (try std.Thread.spawn(.{}, loop, .{self})).detach();
        (try std.Thread.spawn(.{}, sizes, .{self})).detach();
    }

    pub fn lock(self: *Work) void {
        _ = std.c.pthread_mutex_lock(&self.mutex);
    }

    pub fn unlock(self: *Work) void {
        _ = std.c.pthread_mutex_unlock(&self.mutex);
    }

    fn wake(self: *Work) void {
        dvui.refresh(self.win, @src(), null);
    }

    fn open(self: *Work) void {
        const ok = self.readCatalog();
        if (!ok) {
            self.setPhase(.fetching);
            if (api.flatpak_installation_new_system(null, null)) |inst| {
                defer api.g_object_unref(inst);
                _ = api.flatpak_installation_update_appstream_sync(inst, "flathub", null, null, null, null);
            }
            if (!self.readCatalog()) return self.setPhase(.failed);
        }
        self.setPhase(.ready);
    }

    fn setPhase(self: *Work, p: Phase) void {
        self.lock();
        self.phase = p;
        self.version += 1;
        self.unlock();
        self.wake();
    }

    fn readCatalog(self: *Work) bool {
        const xml = mapped() orelse self.unzipped() orelse return false;
        var ar: std.heap.ArenaAllocator = .init(self.gpa);
        const apps = catalog.parse(ar.allocator(), xml) catch return false;
        if (apps.len == 0) return false;
        self.lock();
        self.apps = apps;
        self.unlock();
        return true;
    }

    fn mapped() ?[]const u8 {
        const rc = linux.open(root ++ "appstream.xml", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
        if (linux.errno(rc) != .SUCCESS) return null;
        const fd: i32 = @intCast(rc);
        defer _ = linux.close(fd);
        const len = linux.lseek(fd, 0, linux.SEEK.END);
        if (linux.errno(len) != .SUCCESS or len == 0) return null;
        return std.posix.mmap(null, len, .{ .READ = true }, .{ .TYPE = .PRIVATE }, fd, 0) catch null;
    }

    fn unzipped(self: *Work) ?[]const u8 {
        const r = std.process.run(self.gpa, self.io, .{ .argv = &.{ "gzip", "-dc", root ++ "appstream.xml.gz" }, .stdout_limit = .limited(400 << 20) }) catch return null;
        self.gpa.free(r.stderr);
        return if (r.stdout.len > 0) r.stdout else null;
    }

    fn loop(self: *Work) void {
        self.refresh(false);
        self.refresh(true);
        while (true) {
            self.lock();
            while (self.queue.items.len == 0) _ = std.c.pthread_cond_wait(&self.cond, &self.mutex);
            const job = self.queue.orderedRemove(0);
            self.current = job;
            self.percent.store(0, .monotonic);
            self.ops_done = 0;
            self.cancel = api.g_cancellable_new();
            self.unlock();
            self.wake();
            const err = self.run(job);
            self.refresh(true);
            self.lock();
            self.current = null;
            if (self.cancel) |c| api.g_object_unref(c);
            self.cancel = null;
            if (err) |e| {
                defer api.g_error_free(e);
                if (self.gpa.dupe(u8, std.mem.span(e.message))) |text| self.failures.append(self.gpa, .{ .ref = job.ref, .text = text }) catch {} else |_| {}
            }
            self.version += 1;
            self.unlock();
            self.wake();
        }
    }

    fn canReach() bool {
        const at = api.g_network_address_new("dl.flathub.org", 443);
        defer api.g_object_unref(at);
        return api.g_network_monitor_can_reach(api.g_network_monitor_get_default(), at, null, null) != 0;
    }

    fn refresh(self: *Work, updates: bool) void {
        const inst = api.flatpak_installation_new_system(null, null) orelse return;
        defer api.g_object_unref(inst);
        const list = api.flatpak_installation_list_installed_refs(inst, null, null) orelse return;
        defer api.g_ptr_array_unref(list);
        var err: ?*fp.GError = null;
        const reach = !updates or canReach();
        const newer = if (updates) api.flatpak_installation_list_installed_refs_for_update(inst, null, &err) else null;
        defer if (err) |e| api.g_error_free(e);
        defer if (newer) |n| api.g_ptr_array_unref(n);
        const arena = &self.arenas[1 - self.side];
        _ = arena.reset(.retain_capacity);
        const a = arena.allocator();
        var out: std.ArrayList(Installed) = .empty;
        var count: usize = 0;
        var parts: usize = 0;
        for (list.pdata[0..list.len]) |p| {
            const r: *fp.Ref = @ptrCast(p);
            const full = api.flatpak_ref_format_ref(r) orelse continue;
            defer api.g_free(full);
            const ref = a.dupe(u8, std.mem.span(full)) catch return;
            const update = if (newer) |n| for (n.pdata[0..n.len]) |q| {
                const other = api.flatpak_ref_format_ref(@ptrCast(q)) orelse continue;
                defer api.g_free(other);
                if (std.mem.eql(u8, std.mem.span(other), ref)) break true;
            } else false else false;
            if (update) count += 1;
            if (api.flatpak_ref_get_kind(r) != 0) {
                if (update) parts += 1;
                continue;
            }
            const id = a.dupe(u8, std.mem.span(api.flatpak_ref_get_name(r))) catch return;
            out.append(a, .{
                .id = id,
                .name = if (api.flatpak_installed_ref_get_appdata_name(r)) |n| a.dupe(u8, std.mem.span(n)) catch id else id,
                .version = if (api.flatpak_installed_ref_get_appdata_version(r)) |v| a.dupe(u8, std.mem.span(v)) catch "" else "",
                .ref = ref,
                .size = api.flatpak_installed_ref_get_installed_size(r),
                .update = update,
            }) catch return;
        }
        std.mem.sort(Installed, out.items, {}, struct {
            fn less(_: void, x: Installed, y: Installed) bool {
                return std.ascii.lessThanIgnoreCase(x.name, y.name);
            }
        }.less);
        self.lock();
        self.side = 1 - self.side;
        self.installed = out.items;
        self.updates = count;
        self.parts = parts;
        if (updates) {
            self.checked = true;
            self.check_failed = newer == null or !reach;
        }
        self.version += 1;
        self.unlock();
        self.wake();
    }

    fn run(self: *Work, job: Job) ?*fp.GError {
        var err: ?*fp.GError = null;
        const inst = api.flatpak_installation_new_system(self.cancel, &err) orelse return err;
        defer api.g_object_unref(inst);
        const t = api.flatpak_transaction_new_for_installation(inst, self.cancel, &err) orelse return err;
        defer api.g_object_unref(t);
        api.flatpak_transaction_set_no_interaction(t, 1);
        _ = api.g_signal_connect_data(t, "new-operation", @ptrCast(&onOperation), self, null, 0);
        _ = api.g_signal_connect_data(t, "operation-done", @ptrCast(&onDone), self, null, 0);
        switch (job.kind) {
            .install => if (api.flatpak_transaction_add_install(t, "flathub", job.ref, null, &err) == 0) return err,
            .uninstall => if (api.flatpak_transaction_add_uninstall(t, job.ref, &err) == 0) return err,
            .update => if (job.ref.len > 0) {
                if (api.flatpak_transaction_add_update(t, job.ref, null, null, &err) == 0) return err;
            } else {
                const newer = api.flatpak_installation_list_installed_refs_for_update(inst, self.cancel, &err) orelse return err;
                defer api.g_ptr_array_unref(newer);
                if (newer.len == 0) return null;
                for (newer.pdata[0..newer.len]) |p| {
                    const ref = api.flatpak_ref_format_ref(@ptrCast(p)) orelse continue;
                    defer api.g_free(ref);
                    if (api.flatpak_transaction_add_update(t, ref, null, null, &err) == 0) return err;
                }
            },
        }
        self.weight = 1;
        if (api.flatpak_transaction_run(t, self.cancel, &err) == 0) return err;
        return null;
    }

    fn onOperation(_: *fp.Transaction, _: *fp.Operation, p: *fp.Progress, self: *Work) callconv(.c) void {
        api.flatpak_transaction_progress_set_update_frequency(p, 200);
        _ = api.g_signal_connect_data(p, "changed", @ptrCast(&onProgress), self, null, 0);
        self.show(0);
    }

    fn onProgress(p: *fp.Progress, self: *Work) callconv(.c) void {
        self.show(@floatFromInt(api.flatpak_transaction_progress_get_progress(p)));
    }

    fn onDone(_: *fp.Transaction, _: *fp.Operation, _: ?[*:0]const u8, _: c_int, self: *Work) callconv(.c) void {
        self.ops_done += 1;
        self.show(0);
    }

    fn show(self: *Work, part: f64) void {
        self.percent.store(@intFromFloat(std.math.clamp(self.ops_done * 100 + part, 0, 1e6)), .monotonic);
        self.wake();
    }

    pub fn add(self: *Work, kind: Kind, id: []const u8, ref: []const u8) void {
        const own_id = self.gpa.dupe(u8, id) catch return;
        const own_ref = self.gpa.dupeSentinel(u8, ref, 0) catch return;
        self.lock();
        defer self.unlock();
        self.queue.append(self.gpa, .{ .kind = kind, .id = own_id, .ref = own_ref }) catch return;
        _ = std.c.pthread_cond_broadcast(&self.cond);
    }

    pub fn stop(self: *Work) void {
        self.lock();
        defer self.unlock();
        if (self.cancel) |c| api.g_cancellable_cancel(c);
    }

    pub fn stopAll(self: *Work) void {
        self.lock();
        defer self.unlock();
        self.queue.clearRetainingCapacity();
        if (self.cancel) |c| api.g_cancellable_cancel(c);
    }

    pub fn forget(self: *Work, i: usize) void {
        self.lock();
        defer self.unlock();
        if (i < self.failures.items.len) self.gpa.free(self.failures.orderedRemove(i).text);
        self.version += 1;
    }

    pub fn askSize(self: *Work, ref: []const u8) void {
        const own = self.gpa.dupeSentinel(u8, ref, 0) catch return;
        self.lock();
        defer self.unlock();
        if (self.size_ref) |old| self.gpa.free(old);
        self.size_ref = own;
        _ = std.c.pthread_cond_broadcast(&self.cond);
    }

    fn sizes(self: *Work) void {
        while (true) {
            self.lock();
            while (self.size_ref == null) _ = std.c.pthread_cond_wait(&self.cond, &self.mutex);
            const ref = self.size_ref.?;
            self.size_ref = null;
            self.unlock();
            var got: ?[2]u64 = null;
            if (api.flatpak_installation_new_system(null, null)) |inst| {
                defer api.g_object_unref(inst);
                if (api.flatpak_ref_parse(ref, null)) |r| {
                    defer api.g_object_unref(r);
                    var down: u64 = 0;
                    var disk: u64 = 0;
                    if (api.flatpak_installation_fetch_remote_size_sync(inst, "flathub", r, &down, &disk, null, null) != 0) got = .{ down, disk };
                }
            }
            self.lock();
            if (self.size_of) |old| self.gpa.free(old);
            self.size_of = ref;
            self.size = got;
            self.unlock();
            self.wake();
        }
    }
};
