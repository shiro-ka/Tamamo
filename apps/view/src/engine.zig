const std = @import("std");
const dvui = @import("dvui");
const docs = @import("doc.zig");
const Doc = docs.Doc;
const Want = docs.Want;

const c = std.c;
const max_wants = 24;

pub const Tile = struct { want: Want, px: []u8, doc: u32 };
pub const Hit = struct { page: u32, rect: docs.Rect };
pub const State = enum { empty, loading, ready, failed, locked };

pub const Engine = struct {
    gpa: std.mem.Allocator,
    win: *dvui.Window,
    mutex: c.pthread_mutex_t = .{},
    cond: c.pthread_cond_t = .{},
    doc_mutex: c.pthread_mutex_t = .{},
    asked: std.atomic.Value(bool) = .init(false),

    state: State = .empty,
    doc_id: u32 = 0,
    doc: Doc = .{},
    path: ?[:0]u8 = null,
    password: ?[:0]u8 = null,
    is_pdf: bool = false,
    wants: [max_wants]Want = undefined,
    want_n: usize = 0,
    busy: ?Want = null,
    tiles: std.ArrayList(Tile) = .empty,
    frame: u64 = 0,
    query: ?[:0]u8 = null,
    query_page: u32 = 0,
    query_from: u32 = 0,
    hits: std.ArrayList(Hit) = .empty,

    pub fn start(self: *Engine) !void {
        const t = try std.Thread.spawn(.{}, loop, .{self});
        t.detach();
    }

    pub fn lock(self: *Engine) void {
        _ = c.pthread_mutex_lock(&self.mutex);
    }

    pub fn unlock(self: *Engine) void {
        _ = c.pthread_mutex_unlock(&self.mutex);
    }

    fn poke(self: *Engine) void {
        _ = c.pthread_cond_signal(&self.cond);
    }

    pub fn open(self: *Engine, path: []const u8, password: ?[]const u8, is_pdf: bool) !void {
        const p = try self.gpa.dupeSentinel(u8, path, 0);
        const pw: ?[:0]u8 = if (password) |t| try self.gpa.dupeSentinel(u8, t, 0) else null;
        self.lock();
        defer self.unlock();
        self.clearRequest();
        self.path = p;
        self.password = pw;
        self.is_pdf = is_pdf;
        self.state = .loading;
        self.doc_id +%= 1;
        self.want_n = 0;
        self.dropTiles();
        if (self.query) |q| self.gpa.free(q);
        self.query = null;
        self.hits.clearRetainingCapacity();
        self.poke();
    }

    fn clearRequest(self: *Engine) void {
        if (self.path) |p| self.gpa.free(p);
        if (self.password) |p| {
            std.crypto.secureZero(u8, p);
            self.gpa.free(p);
        }
        self.path = null;
        self.password = null;
    }

    fn dropTiles(self: *Engine) void {
        for (self.tiles.items) |t| self.gpa.free(t.px);
        self.tiles.clearRetainingCapacity();
    }

    pub fn ask(self: *Engine, wants: []const Want) void {
        self.lock();
        defer self.unlock();
        self.want_n = 0;
        for (wants) |w| {
            if (self.want_n == max_wants) break;
            if (self.busy) |b| if (std.meta.eql(b, w)) continue;
            const waiting = for (self.tiles.items) |t| {
                if (std.meta.eql(t.want, w)) break true;
            } else false;
            if (waiting) continue;
            self.wants[self.want_n] = w;
            self.want_n += 1;
        }
        if (self.want_n > 0) self.poke();
    }

    pub fn search(self: *Engine, text: []const u8, from: usize) void {
        const q: ?[:0]u8 = if (text.len > 0) self.gpa.dupeSentinel(u8, text, 0) catch null else null;
        self.lock();
        defer self.unlock();
        if (self.query) |old| self.gpa.free(old);
        self.query = q;
        self.query_page = 0;
        self.query_from = @intCast(from);
        self.hits.clearRetainingCapacity();
        self.poke();
    }

    pub fn tryDoc(self: *Engine) ?*Doc {
        if (c.pthread_mutex_trylock(&self.doc_mutex) != .SUCCESS) {
            self.asked.store(true, .release);
            return null;
        }
        return &self.doc;
    }

    pub fn waitDoc(self: *Engine) *Doc {
        self.asked.store(true, .release);
        _ = c.pthread_mutex_lock(&self.doc_mutex);
        return &self.doc;
    }

    pub fn doneDoc(self: *Engine) void {
        _ = c.pthread_mutex_unlock(&self.doc_mutex);
    }

    fn wake(self: *Engine) void {
        dvui.refresh(self.win, @src(), null);
    }

    fn loop(self: *Engine) void {
        var next_step: i128 = 0;
        self.lock();
        while (true) {
            if (self.path != null) {
                self.load();
                next_step = 0;
                continue;
            }
            if (self.want_n > 0 and self.state == .ready) {
                self.draw();
                continue;
            }
            if (self.state == .ready and self.query != null and self.query_page < self.doc.sizes.len) {
                if (self.asked.swap(false, .acq_rel)) {
                    self.unlock();
                    _ = c.nanosleep(&.{ .sec = 0, .nsec = 30 * std.time.ns_per_ms }, null);
                    self.lock();
                    continue;
                }
                self.findNext();
                continue;
            }
            const delay = if (self.state == .ready) self.doc.delayMs() else null;
            const ms = delay orelse {
                _ = c.pthread_cond_wait(&self.cond, &self.mutex);
                continue;
            };
            const now = nowNs();
            if (next_step == 0) next_step = now + ms * std.time.ns_per_ms;
            if (now >= next_step) {
                _ = c.pthread_mutex_lock(&self.doc_mutex);
                self.doc.step();
                self.doneDoc();
                next_step = 0;
                self.frame += 1;
                self.wake();
                continue;
            }
            var at: c.timespec = undefined;
            _ = c.clock_gettime(.REALTIME, &at);
            const until = @as(i128, at.sec) * std.time.ns_per_s + at.nsec + (next_step - now);
            at.sec = @intCast(@divTrunc(until, std.time.ns_per_s));
            at.nsec = @intCast(@mod(until, std.time.ns_per_s));
            _ = c.pthread_cond_timedwait(&self.cond, &self.mutex, &at);
        }
    }

    fn load(self: *Engine) void {
        const path = self.path.?;
        const password = self.password;
        const id = self.doc_id;
        const is_pdf = self.is_pdf;
        self.path = null;
        self.password = null;
        self.unlock();
        _ = c.pthread_mutex_lock(&self.doc_mutex);
        self.doc.close(self.gpa);
        const got = Doc.open(self.gpa, path, password, is_pdf);
        if (got) |d| self.doc = d else |_| {}
        self.doneDoc();
        self.gpa.free(path);
        if (password) |p| {
            std.crypto.secureZero(u8, p);
            self.gpa.free(p);
        }
        self.lock();
        if (id == self.doc_id) self.state = if (got) |_| .ready else |err| if (err == error.NeedsPassword) .locked else .failed;
        self.wake();
    }

    fn draw(self: *Engine) void {
        const w = self.wants[0];
        self.want_n -= 1;
        std.mem.copyForwards(Want, self.wants[0..self.want_n], self.wants[1 .. self.want_n + 1]);
        self.busy = w;
        const id = self.doc_id;
        self.unlock();
        _ = c.pthread_mutex_lock(&self.doc_mutex);
        const px = if (w.page < self.doc.sizes.len) self.doc.render(self.gpa, w) else error.BadFile;
        self.doneDoc();
        self.lock();
        self.busy = null;
        const pixels = px catch return;
        if (id != self.doc_id) return self.gpa.free(pixels);
        self.tiles.append(self.gpa, .{ .want = w, .px = pixels, .doc = id }) catch return self.gpa.free(pixels);
        self.wake();
    }

    fn findNext(self: *Engine) void {
        const page: u32 = @intCast((self.query_page + self.query_from) % self.doc.sizes.len);
        self.query_page += 1;
        const id = self.doc_id;
        const q = self.gpa.dupeSentinel(u8, self.query.?, 0) catch return;
        defer self.gpa.free(q);
        self.unlock();
        var found: std.ArrayList(docs.Rect) = .empty;
        defer found.deinit(self.gpa);
        _ = c.pthread_mutex_lock(&self.doc_mutex);
        self.doc.find(self.gpa, page, q, &found) catch {};
        self.doneDoc();
        self.lock();
        if (id != self.doc_id or self.query == null or !std.mem.eql(u8, self.query.?, q)) return;
        var at: usize = 0;
        while (at < self.hits.items.len and self.hits.items[at].page < page) at += 1;
        for (found.items, at..) |r, i| self.hits.insert(self.gpa, i, .{ .page = page, .rect = r }) catch break;
        if (found.items.len > 0 or self.query_page == self.doc.sizes.len) self.wake();
    }
};

pub fn nowNs() i128 {
    var ts: c.timespec = undefined;
    _ = c.clock_gettime(.MONOTONIC, &ts);
    return @as(i128, ts.sec) * std.time.ns_per_s + ts.nsec;
}
