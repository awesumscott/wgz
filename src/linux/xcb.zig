//! libxcb, `dlopen`ed, for the one thing Vulkan needs from it: an `xcb_connection_t*` for `VK_KHR_xcb_surface` (see
//! `docs/design/linux-window.md`, "Client libraries"). wgz speaks X11 itself; this second connection is opened for the driver,
//! which presents through it, and wgz only drains its events and closes it. Without the library `open` fails and the window
//! still works.
const std = @import("std");

/// The library's file name. A variable so a test can name a library that is not there.
pub var library_name: [:0]const u8 = "libxcb.so.1";

const Connect = *const fn (display: ?[*:0]const u8, screen: ?*c_int) callconv(.c) ?*anyopaque;
const HasError = *const fn (conn: *anyopaque) callconv(.c) c_int;
const PollForEvent = *const fn (conn: *anyopaque) callconv(.c) ?*anyopaque;
const Disconnect = *const fn (conn: *anyopaque) callconv(.c) void;

/// What can go wrong opening the connection.
pub const Error = error{
    /// `libxcb.so.1` is not there, or lacks an entry point.
    LibraryMissing,
    /// The server could not be reached.
    ConnectFailed,
};

/// A second connection to the X server, owned for the Vulkan driver.
pub const Connection = struct {
    lib: *anyopaque,
    /// The `xcb_connection_t*`.
    conn: *anyopaque,
    has_error: HasError,
    poll_for_event: PollForEvent,
    disconnect: Disconnect,

    /// Opens a connection to `display` (null reads `DISPLAY`).
    pub fn open(display: ?[*:0]const u8) Error!Connection {
        const lib = std.c.dlopen(library_name, .{ .NOW = true }) orelse return error.LibraryMissing;
        errdefer _ = std.c.dlclose(lib);
        const connect: Connect = @ptrCast(@alignCast(std.c.dlsym(lib, "xcb_connect") orelse return error.LibraryMissing));
        const has_error: HasError = @ptrCast(@alignCast(std.c.dlsym(lib, "xcb_connection_has_error") orelse return error.LibraryMissing));
        const poll_for_event: PollForEvent = @ptrCast(@alignCast(std.c.dlsym(lib, "xcb_poll_for_event") orelse return error.LibraryMissing));
        const disconnect: Disconnect = @ptrCast(@alignCast(std.c.dlsym(lib, "xcb_disconnect") orelse return error.LibraryMissing));
        // `xcb_connect` never returns null: a failed connection is one whose error flag is set, and is still to be disconnected.
        const conn = connect(display, null) orelse return error.ConnectFailed;
        if (has_error(conn) != 0) {
            disconnect(conn);
            return error.ConnectFailed;
        }
        return .{ .lib = lib, .conn = conn, .has_error = has_error, .poll_for_event = poll_for_event, .disconnect = disconnect };
    }

    /// Reads and discards the events the server sent on this connection (nothing selects any, but a server may send errors).
    pub fn drain(self: *const Connection) void {
        while (self.poll_for_event(self.conn)) |ev| std.c.free(ev);
    }

    /// Closes the connection and the library. The Vulkan surface made on it must have been released.
    pub fn close(self: *Connection) void {
        self.disconnect(self.conn);
        _ = std.c.dlclose(self.lib);
    }
};
