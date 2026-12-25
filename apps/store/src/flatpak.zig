const std = @import("std");

pub const Installation = opaque {};
pub const Ref = opaque {};
pub const Transaction = opaque {};
pub const Operation = opaque {};
pub const Progress = opaque {};
pub const Cancel = opaque {};
pub const GError = extern struct { domain: u32, code: c_int, message: [*:0]const u8 };
pub const Array = extern struct { pdata: [*]*anyopaque, len: c_uint };

pub const Api = struct {
    flatpak_installation_new_system: *const fn (?*Cancel, ?*?*GError) callconv(.c) ?*Installation,
    flatpak_installation_list_installed_refs: *const fn (*Installation, ?*Cancel, ?*?*GError) callconv(.c) ?*Array,
    flatpak_installation_list_installed_refs_for_update: *const fn (*Installation, ?*Cancel, ?*?*GError) callconv(.c) ?*Array,
    flatpak_installation_fetch_remote_size_sync: *const fn (*Installation, [*:0]const u8, *Ref, *u64, *u64, ?*Cancel, ?*?*GError) callconv(.c) c_int,
    flatpak_installation_update_appstream_sync: *const fn (*Installation, [*:0]const u8, ?[*:0]const u8, ?*c_int, ?*Cancel, ?*?*GError) callconv(.c) c_int,
    flatpak_ref_parse: *const fn ([*:0]const u8, ?*?*GError) callconv(.c) ?*Ref,
    flatpak_ref_format_ref: *const fn (*Ref) callconv(.c) ?[*:0]u8,
    flatpak_ref_get_name: *const fn (*Ref) callconv(.c) [*:0]const u8,
    flatpak_ref_get_kind: *const fn (*Ref) callconv(.c) c_int,
    flatpak_installed_ref_get_appdata_name: *const fn (*Ref) callconv(.c) ?[*:0]const u8,
    flatpak_installed_ref_get_appdata_version: *const fn (*Ref) callconv(.c) ?[*:0]const u8,
    flatpak_installed_ref_get_installed_size: *const fn (*Ref) callconv(.c) u64,
    flatpak_transaction_new_for_installation: *const fn (*Installation, ?*Cancel, ?*?*GError) callconv(.c) ?*Transaction,
    flatpak_transaction_set_no_interaction: *const fn (*Transaction, c_int) callconv(.c) void,
    flatpak_transaction_add_install: *const fn (*Transaction, [*:0]const u8, [*:0]const u8, ?*anyopaque, ?*?*GError) callconv(.c) c_int,
    flatpak_transaction_add_update: *const fn (*Transaction, [*:0]const u8, ?*anyopaque, ?[*:0]const u8, ?*?*GError) callconv(.c) c_int,
    flatpak_transaction_add_uninstall: *const fn (*Transaction, [*:0]const u8, ?*?*GError) callconv(.c) c_int,
    flatpak_transaction_run: *const fn (*Transaction, ?*Cancel, ?*?*GError) callconv(.c) c_int,
    flatpak_transaction_operation_get_download_size: *const fn (*Operation) callconv(.c) u64,
    g_network_address_new: *const fn ([*:0]const u8, u16) callconv(.c) *anyopaque,
    g_network_monitor_get_default: *const fn () callconv(.c) *anyopaque,
    g_network_monitor_can_reach: *const fn (*anyopaque, *anyopaque, ?*Cancel, ?*?*GError) callconv(.c) c_int,
    flatpak_transaction_progress_get_progress: *const fn (*Progress) callconv(.c) c_int,
    flatpak_transaction_progress_set_update_frequency: *const fn (*Progress, c_uint) callconv(.c) void,

    g_ptr_array_unref: *const fn (*Array) callconv(.c) void,
    g_error_free: *const fn (*GError) callconv(.c) void,
    g_free: *const fn (?*anyopaque) callconv(.c) void,
    g_object_unref: *const fn (*anyopaque) callconv(.c) void,
    g_signal_connect_data: *const fn (*anyopaque, [*:0]const u8, *const anyopaque, ?*anyopaque, ?*anyopaque, c_int) callconv(.c) c_ulong,
    g_cancellable_new: *const fn () callconv(.c) ?*Cancel,
    g_cancellable_cancel: *const fn (*Cancel) callconv(.c) void,
};

const libs = [_]struct { name: [:0]const u8, prefix: []const u8 }{
    .{ .name = "libflatpak.so.0", .prefix = "flatpak_" },
    .{ .name = "libgobject-2.0.so.0", .prefix = "g_object_" },
    .{ .name = "libgobject-2.0.so.0", .prefix = "g_signal_" },
    .{ .name = "libgio-2.0.so.0", .prefix = "g_cancellable_" },
    .{ .name = "libgio-2.0.so.0", .prefix = "g_network_" },
    .{ .name = "libglib-2.0.so.0", .prefix = "g_" },
};

pub var api: Api = undefined;

pub fn load() !void {
    @setEvalBranchQuota(20000);
    var handles: [libs.len]*anyopaque = undefined;
    for (libs, &handles) |l, *h| h.* = std.c.dlopen(l.name, .{ .NOW = true }) orelse {
        std.log.err("{s} がありません", .{l.name});
        return error.NoLibrary;
    };
    inline for (comptime std.meta.fieldNames(Api)) |name| {
        const at = comptime for (libs, 0..) |l, i| {
            if (std.mem.startsWith(u8, name, l.prefix)) break i;
        } else unreachable;
        const p = std.c.dlsym(handles[at], name) orelse {
            std.log.err("{s} がありません", .{name});
            return error.NoLibrary;
        };
        @field(api, name) = @ptrCast(@alignCast(p));
    }
}
