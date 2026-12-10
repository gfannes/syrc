// Output from `rake export[walker,cli,Log,profile,naft,util,comm,pipe,fs,fmt,flush,Env]` from https://github.com/gfannes/rubr from 2026-12-10

const std = @import("std");
const builtin = @import("builtin");

// Export from 'src/walker.zig'
pub const walker = struct {
    // &todo Take `.gitignore` and `.ignore` into account
    
    pub const Offsets = struct {
        base: usize = 0,
        name: usize = 0,
    };
    
    pub const Kind = enum {
        Enter,
        Leave,
        File,
    };
    
    pub const Walker = struct {
        const Ignore = struct { buffer: Buffer = undefined, ignore: ignore.Ignore = undefined, path_len: usize = 0 };
        const IgnoreStack = std.ArrayList(Ignore);
        const Buffer = std.ArrayList(u8);
    
        env: Env,
    
        filter: Filter = .{},
    
        // We keep track of the current path as a []const u8. If the caller has to do this,
        // he has to use Dir.realPath() which is less efficient.
        buffer: [std.fs.max_path_bytes]u8 = undefined,
        path: []const u8 = &.{},
        base: usize = undefined,
    
        ignore_offset: usize = 0,
    
        ignore_stack: IgnoreStack = .empty,
    
        pub fn deinit(self: *Walker) void {
            for (self.ignore_stack.items) |*item| {
                item.ignore.deinit();
                item.buffer.deinit(self.env.a);
            }
            self.ignore_stack.deinit(self.env.a);
        }
    
        // cb() is passed:
        // - dir: std.Io.Dir
        // - path: full path of file/folder
        // - offsets: optional offsets for basename and filename. Only for the toplevel Enter/Leave is this null to avoid out of bound reading
        // - kind: Enter/Leave/File
        pub fn walk(self: *Walker, basedir: std.Io.Dir, cb: anytype) !void {
            const len = try basedir.realPathFile(self.env.io, ".", &self.buffer);
            self.path = self.buffer[0..len];
            self.base = self.path.len + 1;
    
            var dir = try basedir.openDir(self.env.io, ".", .{ .iterate = true });
            defer dir.close(self.env.io);
    
            const path = self.path;
    
            switch (@TypeOf(try cb.call(dir, path, null, Kind.Enter))) {
                bool => {
                    const recurse: bool = try cb.call(dir, path, null, Kind.Enter);
                    if (recurse)
                        try self._walk(dir, cb);
                    _ = try cb.call(dir, path, null, Kind.Leave);
                },
                void => {
                    try cb.call(dir, path, null, Kind.Enter);
    
                    try self._walk(dir, cb);
    
                    try cb.call(dir, path, null, Kind.Leave);
                },
                else => @compileError("Expected rubr.walker.Walker.cb.call() to return bool or void"),
            }
        }
    
        fn _walk(self: *Walker, dir: std.Io.Dir, cb: anytype) !void {
            var added_ignore = false;
    
            if (dir.openFile(self.env.io, ".gitignore", .{})) |file| {
                defer file.close(self.env.io);
    
                const stat = try file.stat(self.env.io);
    
                var ig = Ignore{ .buffer = try Buffer.initCapacity(self.env.a, stat.size) };
                try ig.buffer.resize(self.env.a, stat.size);
                var buf: [1024]u8 = undefined;
                var reader = file.reader(self.env.io, &buf);
                try reader.interface.readSliceAll(ig.buffer.items);
    
                ig.ignore = try ignore.Ignore.initFromContent(ig.buffer.items, self.env.a);
                ig.path_len = self.path.len;
                try self.ignore_stack.append(self.env.a, ig);
    
                self.ignore_offset = ig.path_len + 1;
    
                added_ignore = true;
            } else |_| {}
    
            var it = dir.iterate();
            while (try it.next(self.env.io)) |el| {
                if (!self.filter.call(dir, el))
                    continue;
    
                const orig_path_len = self.path.len;
                defer self.path.len = orig_path_len;
    
                const offsets = Offsets{ .base = self.base, .name = self.path.len + 1 };
                self._append_to_path(el.name);
    
                switch (el.kind) {
                    std.Io.File.Kind.file => {
                        if (slc.last(self.ignore_stack.items)) |e| {
                            const ignore_path = self.path[self.ignore_offset..];
                            if (e.ignore.match(ignore_path))
                                continue;
                        }
    
                        _ = try cb.call(dir, self.path, offsets, Kind.File);
                    },
                    std.Io.File.Kind.directory => {
                        if (slc.last(self.ignore_stack.items)) |e| {
                            const ignore_path = self.path[self.ignore_offset..];
                            if (e.ignore.match(ignore_path))
                                continue;
                        }
    
                        var subdir = try dir.openDir(self.env.io, el.name, .{ .iterate = true });
                        defer subdir.close(self.env.io);
    
                        const path = self.path;
    
                        switch (@TypeOf(try cb.call(subdir, path, offsets, Kind.Enter))) {
                            bool => {
                                const recurse: bool = try cb.call(subdir, path, offsets, Kind.Enter);
                                if (recurse)
                                    try self._walk(subdir, cb);
                                _ = try cb.call(subdir, path, offsets, Kind.Leave);
                            },
                            void => {
                                try cb.call(subdir, path, offsets, Kind.Enter);
                                try self._walk(subdir, cb);
                                try cb.call(subdir, path, offsets, Kind.Leave);
                            },
                            else => @compileError("Expected rubr.walker.Walker.cb.call() to return bool or void"),
                        }
                    },
                    else => {},
                }
            }
    
            if (added_ignore) {
                if (self.ignore_stack.pop()) |v| {
                    var v_mut = v;
                    v_mut.buffer.deinit(self.env.a);
                    v_mut.ignore.deinit();
                }
    
                self.ignore_offset = if (slc.last(self.ignore_stack.items)) |x| x.path_len + 1 else 0;
            }
        }
    
        fn _append_to_path(self: *Walker, name: []const u8) void {
            self.buffer[self.path.len] = '/';
            self.path.len += 1;
    
            std.mem.copyForwards(u8, self.buffer[self.path.len..], name);
            self.path.len += name.len;
        }
    };
    
    pub const Filter = struct {
        // Skip hidden files by default
        hidden: bool = true,
    
        // Skip files with following extensions. Include '.' in extension.
        extensions: []const []const u8 = &.{},
    
        fn call(self: Filter, _: std.Io.Dir, entry: std.Io.Dir.Entry) bool {
            if (self.hidden and is_hidden(entry.name))
                return false;
    
            const my_ext = std.fs.path.extension(entry.name);
            for (self.extensions) |ext| {
                if (std.mem.eql(u8, my_ext, ext))
                    return false;
            }
    
            return true;
        }
    };
    
    fn is_hidden(name: []const u8) bool {
        return name.len > 0 and name[0] == '.';
    }
    

    // Export from 'src/walker/ignore.zig'
    pub const ignore = struct {
        pub const Ignore = struct {
            const Self = @This();
            const Globs = std.ArrayList(glb.Glob);
            const Strings = std.ArrayList([]const u8);
        
            a: std.mem.Allocator,
            globs: Globs = .empty,
            antiglobs: Globs = .empty,
        
            pub fn init(a: std.mem.Allocator) Ignore {
                return Ignore{ .a = a };
            }
        
            pub fn deinit(self: *Self) void {
                for ([_]*Globs{ &self.globs, &self.antiglobs }) |globs| {
                    for (globs.items) |*item|
                        item.deinit();
                    globs.deinit(self.a);
                }
            }
        
            pub fn initFromFile(dir: std.Io.Dir, name: []const u8, a: std.mem.Allocator) !Self {
                const file = try dir.openFile(name, .{});
                defer file.close();
        
                const stat = try file.stat();
        
                const r = file.reader();
        
                const content = try r.readAllAlloc(a, stat.size);
                defer a.free(content);
        
                return initFromContent(content, a);
            }
        
            pub fn initFromContent(content: []const u8, a: std.mem.Allocator) !Self {
                var self = Self.init(a);
                errdefer self.deinit();
        
                var strange_content: strng.Strange = .init(content);
                while (strange_content.popLine()) |line| {
                    var strange_line: strng.Strange = .init(line);
        
                    // Trim
                    _ = strange_line.popMany(' ');
                    _ = strange_line.popManyBack(' ');
        
                    if (strange_line.popMany('#') > 0)
                        // Skip comments
                        continue;
        
                    if (strange_line.empty())
                        continue;
        
                    const is_anti = strange_line.popMany('!') > 0;
                    const globs = if (is_anti) &self.antiglobs else &self.globs;
        
                    // '*.txt'    ignores '**/*.txt'
                    // 'dir/'     ignores '**/dir/**'
                    // '/dir/'    ignores 'dir/**'
                    // 'test.txt' ignores '**/test.txt'
                    var config = glb.Config{};
                    if (strange_line.popMany('/') == 0)
                        config.front = "**";
                    config.pattern = strange_line.str();
                    if (strange_line.back() == '/')
                        config.back = "**";
        
                    try globs.append(a, try glb.Glob.init(config, a));
                }
        
                return self;
            }
        
            pub fn addExt(self: *Ignore, ext: []const u8) !void {
                const buffer: [128]u8 = undefined;
                const fba = std.heap.FixedBufferAllocator.init(buffer);
                const my_ext = try std.mem.concat(fba, u8, &[_][]const u8{ ".", ext });
        
                const glob_config = glb.Config{ .pattern = my_ext, .front = "**" };
                try self.globs.append(self.a, try glb.Glob.init(glob_config, self.globs.allocator));
            }
        
            pub fn match(self: Self, fp: []const u8) bool {
                var ret = false;
                for (self.globs.items) |item| {
                    if (item.match(fp))
                        ret = true;
                }
                for (self.antiglobs.items) |item| {
                    if (item.match(fp))
                        ret = false;
                }
                return ret;
            }
        };
        
    };
};

// Export from 'src/slc.zig'
pub const slc = struct {
    pub fn isEmpty(slice: anytype) bool {
        return slice.len == 0;
    }
    
    pub fn first(slice: anytype) ?@TypeOf(slice[0]) {
        return if (slice.len > 0) slice[0] else null;
    }
    pub fn firstPtr(slice: anytype) ?@TypeOf(&slice[0]) {
        return if (slice.len > 0) &slice[0] else null;
    }
    pub fn firstPtrUnsafe(slice: anytype) @TypeOf(&slice[0]) {
        return &slice[0];
    }
    
    pub fn last(slice: anytype) ?@TypeOf(slice[0]) {
        return if (slice.len > 0) slice[slice.len - 1] else null;
    }
    pub fn lastPtr(slice: anytype) ?@TypeOf(&slice[0]) {
        return if (slice.len > 0) &slice[slice.len - 1] else null;
    }
    pub fn lastPtrUnsafe(slice: anytype) @TypeOf(&slice[0]) {
        return &slice[slice.len - 1];
    }
    
    pub fn get(slice: anytype, ix: usize) ?@TypeOf(slice[0]) {
        return if (slice.len > ix) slice[ix] else null;
    }
    pub fn getBack(slice: anytype, ix: usize) ?@TypeOf(slice[0]) {
        return if (slice.len > ix) slice[slice.len - 1 - ix] else null;
    }
    
    pub fn getPtr(slice: anytype, ix: usize) ?@TypeOf(&slice[0]) {
        return if (slice.len > ix) &slice[ix] else null;
    }
    pub fn getBackPtr(slice: anytype, ix: usize) ?@TypeOf(&slice[0]) {
        return if (slice.len > ix) &slice[slice.len - 1 - ix] else null;
    }
    
};

// Export from 'src/Env.zig'
pub const Env = struct {
    const Env_ = @This();
    
    // General purpose allocator
    a: std.mem.Allocator = undefined,
    // Arena allocator
    aa: std.mem.Allocator = undefined,
    
    io: std.Io = undefined,
    envmap: *const std.process.Environ.Map = undefined,
    
    log: *const Log = undefined,
    
    stdout: *std.Io.Writer = undefined,
    stderr: *std.Io.Writer = undefined,
    
    pub const Instance = struct {
        const Self = @This();
        const DA = std.heap.DebugAllocator(.{});
        const AA = std.heap.ArenaAllocator;
        const StdIO = struct {
            stdout_writer: std.Io.File.Writer = undefined,
            stderr_writer: std.Io.File.Writer = undefined,
            stdout_buffer: [4096]u8 = undefined,
            stderr_buffer: [4096]u8 = undefined,
            fn init(self: *@This(), io: std.Io) void {
                self.stdout_writer = std.Io.File.stdout().writerStreaming(io, &self.stdout_buffer);
                self.stderr_writer = std.Io.File.stderr().writerStreaming(io, &self.stderr_buffer);
            }
            fn deinit(self: *@This()) void {
                self.stdout_writer.interface.flush() catch {};
                self.stderr_writer.interface.flush() catch {};
            }
        };
    
        environ: std.process.Environ = std.process.Environ.empty,
        envmap: std.process.Environ.Map = undefined,
        log: Log = undefined,
        gpa: DA = undefined,
        aa: AA = undefined,
        io_threaded: std.Io.Threaded = undefined,
        io: std.Io = undefined,
        start_ts: std.Io.Timestamp = undefined,
        stdio: StdIO = undefined,
    
        pub fn init(self: *Self) void {
            self.gpa = DA{};
            const a = self.gpa.allocator();
            self.envmap = self.environ.createMap(a) catch std.process.Environ.Map.init(a);
            self.aa = AA.init(a);
            self.io_threaded = std.Io.Threaded.init(a, .{ .environ = self.environ });
            self.io = self.io_threaded.io();
            self.log = Log{ .io = self.io };
            self.log.init();
            self.start_ts = std.Io.Clock.now(.real, self.io);
            self.stdio.init(self.io);
        }
        pub fn deinit(self: *Self) void {
            self.stdio.deinit();
            self.log.deinit();
            self.io_threaded.deinit();
            self.aa.deinit();
            self.envmap.deinit();
            if (self.gpa.deinit() == .leak) {
                self.log.err("Found memory leaks in Env\n", .{}) catch {};
            }
        }
    
        pub fn env(self: *Self) Env_ {
            return .{
                .a = self.gpa.allocator(),
                .aa = self.aa.allocator(),
                .io = self.io,
                .envmap = &self.envmap,
                .log = &self.log,
                .stdout = &self.stdio.stdout_writer.interface,
                .stderr = &self.stdio.stderr_writer.interface,
            };
        }
    
        pub fn duration_ns(self: Self) i96 {
            const duration = self.start_ts.durationTo(std.Io.Clock.now(.real, self.io));
            return duration.nanoseconds;
        }
    };
    
    pub fn for_ut() Env_ {
        const ut = std.testing;
        return .{
            .a = ut.allocator,
            .aa = ut.allocator,
            .io = ut.io,
        };
    }
    
    pub fn duration_ns(env: Env_) i96 {
        const inst: *const Instance = @alignCast(@fieldParentPtr("log", env.log));
        return inst.duration_ns();
    }
    
};

// Export from 'src/strng.zig'
pub const strng = struct {
    // &todo Support avoiding escaping with balanced brackets
    // &todo Implement escaping
    // &todo Support creating file/folder tree for UTs (mod+cli)
    // &todo Create spec
    // - Support for post-body attributes?
    
    pub const Strange = struct {
        const Self = @This();
    
        // For performance, we use two pointers iso a slice: popping at the front does not require a len update.
        begin: [*]const u8,
        end: [*]const u8,
    
        pub fn init(content: []const u8) Self {
            return .{ .begin = content.ptr, .end = content.ptr + content.len };
        }
    
        const empty_slice: []const u8 = &.{};
        pub fn clear(self: *Self) void {
            self.begin = empty_slice.ptr;
            self.end = empty_slice.ptr;
        }
    
        pub fn empty(self: Self) bool {
            return self.begin == self.end;
        }
        pub fn size(self: Self) usize {
            return self.end - self.begin;
        }
    
        pub fn str(self: Self) []const u8 {
            return self.begin[0..self.size()];
        }
    
        pub fn front(self: Self) ?u8 {
            if (self.empty())
                return null;
            return self.begin[0];
        }
        pub fn back(self: Self) ?u8 {
            const s = self.size();
            if (s == 0)
                return null;
            return self.begin[s - 1];
        }
    
        pub fn popAll(self: *Self) ?[]const u8 {
            if (self.empty())
                return null;
            defer self.clear();
            return self.str();
        }
    
        pub fn popMany(self: *Self, ch: u8) usize {
            const s = self.size();
            for (0..s) |ix| {
                if (self.begin[ix] != ch) {
                    self._popFront(ix);
                    return ix;
                }
            }
            defer self.clear();
            return self.size();
        }
        pub fn popManyBack(self: *Self, ch: u8) usize {
            var count: usize = 0;
            {
                var s = self.size();
                while (s > 0 and self.begin[s - 1] == ch) {
                    s -= 1;
                    count += 1;
                }
            }
            self._popBack(count);
            return count;
        }
    
        // Pops ch as well but won't include this in the return slice
        pub fn popTo(self: *Self, ch: u8) ?[]const u8 {
            if (std.mem.indexOfScalar(u8, self.str(), ch)) |ix| {
                defer self._popFront(ix + 1);
                return self.begin[0..ix];
            } else {
                return null;
            }
        }
    
        pub fn popChar(self: *Self, ch: u8) bool {
            if (!self.empty() and self.begin[0] == ch) {
                self._popFront(1);
                return true;
            }
            return false;
        }
        pub fn popCharBack(self: *Self, ch: u8) bool {
            const s = self.size();
            if (s > 0 and self.begin[s - 1] == ch) {
                self._popBack(1);
                return true;
            }
            return false;
        }
    
        pub fn popOne(self: *Self) ?u8 {
            if (self.empty())
                return null;
            defer self._popFront(1);
            return self.begin[0];
        }
        pub fn popOneBack(self: *Self) ?u8 {
            const s = self.size();
            if (s == 0)
                return null;
            defer self._popBack(1);
            return self.begin[s - 1];
        }
    
        pub fn popStr(self: *Self, s: []const u8) bool {
            if (!std.mem.startsWith(u8, self.str(), s))
                return false;
            self._popFront(s.len);
            return true;
        }
        pub fn popStrBack(self: *Self, s: []const u8) bool {
            if (!std.mem.endsWith(u8, self.str(), s))
                return false;
            self._popBack(s.len);
            return true;
        }
    
        pub fn popLine(self: *Self) ?[]const u8 {
            if (self.empty())
                return null;
    
            var line = self.str();
            if (std.mem.indexOfScalar(u8, line, '\n')) |ix| {
                line.len = if (ix > 0 and line[ix - 1] == '\r') ix - 1 else ix;
                self._popFront(ix + 1);
            } else {
                self.clear();
            }
    
            return line;
        }
    
        pub fn popInt(self: *Self, T: type) ?T {
            // Find number of chars comprising number
            var slice = self.str();
            for (slice, 0..) |ch, ix| {
                switch (ch) {
                    '0'...'9', '-', '+' => {},
                    else => {
                        slice.len = ix;
                        break;
                    },
                }
            }
            if (std.fmt.parseInt(T, slice, 10) catch null) |v| {
                self._popFront(slice.len);
                return v;
            }
            return null;
        }
    
        pub fn popIntMaxCount(self: *Self, T: type, max_count: usize) ?T {
            // Find number of chars comprising number
            const count = @min(max_count, self.size());
            var slice = self.begin[0..count];
            for (slice, 0..) |ch, ix| {
                switch (ch) {
                    '0'...'9' => {},
                    '-', '+' => if (ix > 0) {
                        slice.len = ix;
                        break;
                    },
                    else => {
                        slice.len = ix;
                        break;
                    },
                }
            }
            if (std.fmt.parseInt(T, slice, 10) catch null) |v| {
                self._popFront(slice.len);
                return v;
            }
            return null;
        }
    
        pub fn popFront(self: *Self, count: usize) ?[]const u8 {
            if (self.size() < count)
                return null;
            defer self._popFront(count);
            return self.begin[0..count];
        }
        pub fn popBack(self: *Self, count: usize) ?[]const u8 {
            const s = self.size();
            if (s < count)
                return null;
            defer self._popBack(count);
            return self.begin[s - count .. s];
        }
    
        fn _popFront(self: *Self, count: usize) void {
            self.begin += count;
        }
        fn _popBack(self: *Self, count: usize) void {
            self.end -= count;
        }
    };
    
};

// Export from 'src/glb.zig'
pub const glb = struct {
    // &todo Support '?' pattern
    
    const Error = error{
        EmptyPattern,
        IllegalWildcard,
    };
    
    const Wildcard = enum {
        None,
        Some, // '*': All characters except path separator '/'
        All, // '**': All characters
    
        pub fn fromStr(str: []const u8) !Wildcard {
            if (str.len == 0)
                return Wildcard.None;
            if (std.mem.eql(u8, str, "*"))
                return Wildcard.Some;
            if (std.mem.eql(u8, str, "**"))
                return Wildcard.All;
            return Error.IllegalWildcard;
        }
    
        pub fn max(a: Wildcard, b: Wildcard) Wildcard {
            return switch (a) {
                Wildcard.None => b,
                Wildcard.Some => if (b == Wildcard.None) a else b,
                Wildcard.All => a,
            };
        }
    };
    
    // A Part is easy to match: search for str and check if whatever in-between matches with wildcard
    const Part = struct {
        wildcard: Wildcard,
        str: []const u8,
    };
    
    pub const Config = struct {
        pattern: []const u8 = &.{},
        front: []const u8 = &.{},
        back: []const u8 = &.{},
    };
    
    pub const Glob = struct {
        const Self = @This();
        const Parts = std.ArrayList(Part);
    
        a: std.mem.Allocator,
        parts: Parts = .empty,
        config: ?*Config = null,
    
        pub fn init(config: Config, ma: std.mem.Allocator) !Glob {
            // Create our own copy of config to unsure it outlives self
            const my_config = try ma.create(Config);
            my_config.pattern = try ma.dupe(u8, config.pattern);
            my_config.front = try ma.dupe(u8, config.front);
            my_config.back = try ma.dupe(u8, config.back);
    
            var ret = try initUnmanaged(my_config.*, ma);
            ret.config = my_config;
    
            return ret;
        }
    
        // Assumes config outlives self
        pub fn initUnmanaged(config: Config, a: std.mem.Allocator) !Glob {
            if (config.pattern.len == 0)
                return Error.EmptyPattern;
    
            var glob = Glob{ .a = a };
    
            var strange: strng.Strange = .init(config.pattern);
    
            var wildcard = try Wildcard.fromStr(config.front);
    
            while (true) {
                if (strange.popTo('*')) |str| {
                    if (str.len > 0) {
                        try glob.parts.append(a, Part{ .wildcard = wildcard, .str = str });
                    }
    
                    // We found a single '*', check for more '*' to decide if we can match path separators as well
                    {
                        const new_wildcard = if (strange.popMany('*') > 0) Wildcard.All else Wildcard.Some;
    
                        if (str.len == 0) {
                            // When pattern starts with a '*', keep the config.front wildcard if it is stronger
                            wildcard = Wildcard.max(wildcard, new_wildcard);
                        } else {
                            wildcard = new_wildcard;
                        }
                    }
    
                    if (strange.empty()) {
                        // We popped everything from strange and will hence not enter below's branch: setup wildcard according to config.back
                        const new_wildcard = try Wildcard.fromStr(config.back);
                        wildcard = Wildcard.max(wildcard, new_wildcard);
                    }
                } else if (strange.popAll()) |str| {
                    try glob.parts.append(a, Part{ .wildcard = wildcard, .str = str });
    
                    wildcard = try Wildcard.fromStr(config.back);
                } else {
                    try glob.parts.append(a, Part{ .wildcard = wildcard, .str = "" });
                    break;
                }
            }
    
            return glob;
        }
    
        pub fn deinit(self: *Self) void {
            self.parts.deinit(self.a);
            if (self.config) |el| {
                self.a.free(el.pattern);
                self.a.free(el.front);
                self.a.free(el.back);
                self.a.destroy(el);
            }
        }
    
        pub fn match(self: Self, haystack: []const u8) bool {
            return _match(self.parts.items, haystack);
        }
    
        fn _match(parts: []const Part, haystack: []const u8) bool {
            if (parts.len == 0)
                return true;
    
            const part = &parts[0];
    
            switch (part.wildcard) {
                Wildcard.None => {
                    if (part.str.len == 0) {
                        // This is a special case with an empty part.str: this should only for the last part
                        std.debug.assert(parts.len == 1);
    
                        // None only matches if we are at the end
                        return haystack.len == 0;
                    }
    
                    if (!std.mem.startsWith(u8, haystack, part.str))
                        return false;
    
                    return _match(parts[1..], haystack[part.str.len..]);
                },
                Wildcard.Some => {
                    if (part.str.len == 0) {
                        // This is a special case with an empty part.str: this should only for the last part
                        std.debug.assert(parts.len == 1);
    
                        // Accept a full match if there is no path separator
                        return std.mem.indexOfScalar(u8, haystack, '/') == null;
                    } else {
                        var start: usize = 0;
                        while (start < haystack.len) {
                            if (std.mem.indexOf(u8, haystack[start..], part.str)) |ix| {
                                if (std.mem.indexOfScalar(u8, haystack[start .. start + ix], '/')) |_|
                                    // We found a path separator: this is not a match
                                    return false;
                                if (_match(parts[1..], haystack[start + ix + part.str.len ..]))
                                    // We found a match for the other parts
                                    return true;
                                // No match found downstream: try to match part.str further in haystack
                                start += ix + 1;
                            }
                            break;
                        }
                    }
                    return false;
                },
                Wildcard.All => {
                    if (part.str.len == 0) {
                        // This is a special case with an empty part.str: this should only be used for the last part
                        std.debug.assert(parts.len == 1);
    
                        // Accept a full match until the end if this is the last part.
                        // If this is not the last part, something unexpected happened: Glob.init() should not produce something like that
                        return parts.len == 1;
                    } else {
                        var start: usize = 0;
                        while (start < haystack.len) {
                            if (std.mem.indexOf(u8, haystack[start..], part.str)) |ix| {
                                if (_match(parts[1..], haystack[start + ix + part.str.len ..]))
                                    // We found a match for the other parts
                                    return true;
                                // No match found downstream: try to match part.str further in haystack
                                start += ix + 1;
                            }
                            break;
                        }
                    }
                    return false;
                },
            }
        }
    };
    
};

// Export from 'src/Log.zig'
pub const Log = struct {
    pub const Error = error{FilePathTooLong};
    
    // &improv: Support both buffered and non-buffered logging
    const Self = @This();
    
    const Autoclean = struct {
        buffer: [std.fs.max_path_bytes]u8 = undefined,
        filepath: []const u8 = &.{},
    };
    
    io: std.Io,
    
    _do_close: bool = false,
    _file: std.Io.File = undefined,
    
    _buffer: [1024]u8 = undefined,
    _writer: std.Io.File.Writer = undefined,
    
    _io: *std.Io.Writer = undefined,
    
    _lvl: usize = 0,
    
    _autoclean: ?Autoclean = null,
    
    pub fn init(self: *Self) void {
        self._file = std.Io.File.stdout();
        self.initWriter();
    }
    pub fn deinit(self: *Self) void {
        self.closeWriter() catch {};
        if (self._autoclean) |autoclean| {
            std.Io.Dir.deleteFileAbsolute(self.io, autoclean.filepath) catch {};
        }
    }
    
    // Any '%' in 'filepath' will be replaced with the process id
    const Options = struct {
        autoclean: bool = false,
    };
    pub fn toFile(self: *Self, filepath: []const u8, options: Options) !void {
        try self.closeWriter();
    
        var pct_count: usize = 0;
        for (filepath) |ch| {
            if (ch == '%')
                pct_count += 1;
        }
    
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const filepath_clean = if (pct_count > 0) blk: {
            var pid_buf: [32]u8 = undefined;
            const pid_str = try std.fmt.bufPrint(&pid_buf, "{}", .{std.c.getpid()});
            if (filepath.len + pct_count * pid_str.len >= buf.len)
                return Error.FilePathTooLong;
            var ix: usize = 0;
            for (filepath) |ch| {
                if (ch == '%') {
                    for (pid_str) |c| {
                        buf[ix] = c;
                        ix += 1;
                    }
                } else {
                    buf[ix] = ch;
                    ix += 1;
                }
            }
            break :blk buf[0..ix];
        } else blk: {
            break :blk filepath;
        };
    
        if (std.fs.path.isAbsolute(filepath_clean)) {
            self._file = try std.Io.Dir.createFileAbsolute(self.io, filepath_clean, .{});
            if (options.autoclean) {
                self._autoclean = undefined;
                const fp = self._autoclean.?.buffer[0..filepath_clean.len];
                std.mem.copyForwards(u8, fp, filepath_clean);
                if (self._autoclean) |*autoclean| {
                    autoclean.filepath = fp;
                }
            }
        } else {
            self._file = try std.Io.Dir.cwd().createFile(self.io, filepath_clean, .{});
        }
        self._do_close = true;
    
        self.initWriter();
    }
    
    pub fn toStdout(self: *Self) !void {
        try self.closeWriter();
    
        self._file = std.Io.File.stdout();
        self.initWriter();
    }
    pub fn toStderr(self: *Self) !void {
        try self.closeWriter();
    
        self._file = std.Io.File.stderr();
        self.initWriter();
    }
    
    pub fn setLevel(self: *Self, lvl: usize) void {
        self._lvl = lvl;
    }
    
    pub fn writer(self: Self) *std.Io.Writer {
        return self._io;
    }
    
    pub fn print(self: Self, comptime fmtstr: []const u8, args: anytype) !void {
        try self._io.print(fmtstr, args);
        try self._io.flush();
    }
    pub fn info(self: Self, comptime fmtstr: []const u8, args: anytype) !void {
        try self.print("Info: " ++ fmtstr, args);
    }
    pub fn warning(self: Self, comptime fmtstr: []const u8, args: anytype) !void {
        try self.print("Warning: " ++ fmtstr, args);
    }
    pub fn err(self: Self, comptime fmtstr: []const u8, args: anytype) !void {
        try self.print("Error: " ++ fmtstr, args);
    }
    
    pub fn level(self: Self, lvl: usize) ?*std.Io.Writer {
        if (self._lvl >= lvl)
            return self._io;
        return null;
    }
    
    fn initWriter(self: *Self) void {
        // Service managers can append standard output to a shared log file.
        self._writer = if (self._do_close)
            self._file.writer(self.io, &self._buffer)
        else
            self._file.writerStreaming(self.io, &self._buffer);
        self._io = &self._writer.interface;
    }
    fn closeWriter(self: *Self) !void {
        try self._io.flush();
        if (self._do_close) {
            self._file.close(self.io);
            self._do_close = false;
        }
    }
    
};

// Export from 'src/cli.zig'
pub const cli = struct {
    // Allocates everything on env.aa: no need for deinit() or lifetime management
    pub const Args = struct {
        const Self = @This();
    
        a: std.mem.Allocator,
        argv: [][]const u8 = &.{},
        orig_len: ?usize = null,
        head: usize = 0,
    
        pub fn deinit(self: *Self) void {
            for (self.argv) |arg|
                self.a.free(arg);
            if (self.orig_len) |orig_len|
                self.argv.len = orig_len;
            self.a.free(self.argv);
        }
    
        pub fn setupFromOS(self: *Self, os_args: std.process.Args) !void {
            self.argv = try self.a.alloc([]const u8, os_args.vector.len);
    
            var it = try os_args.iterateAllocator(self.a);
            defer it.deinit();
    
            var ix: usize = 0;
            while (it.next()) |os_arg| : (ix += 1)
                self.argv[ix] = try self.a.dupe(u8, os_arg);
    
            // This is necessary for Windows: os_args.vector.len is too long.
            self.orig_len = self.argv.len;
            self.argv.len = ix;
        }
        pub fn setupFromData(self: *Self, argv: []const []const u8) !void {
            self.argv = try self.a.alloc([]const u8, argv.len);
    
            for (argv, 0..) |slice, ix|
                self.argv[ix] = try self.a.dupe(u8, slice);
        }
    
        pub fn pop(self: *Self) ?Arg {
            if (self.head == self.argv.len)
                return null;
    
            defer self.head += 1;
            return Arg{ .arg = self.argv[self.head] };
        }
    
        // Can only be called when there was something popped first
        pub fn unpop(self: *Self) void {
            if (self.head > 0)
                self.head -= 1;
        }
    };
    
    pub const Arg = struct {
        const Self = @This();
    
        arg: []const u8,
    
        pub fn is(self: Arg, sh: []const u8, lh: []const u8) bool {
            return std.mem.eql(u8, self.arg, sh) or std.mem.eql(u8, self.arg, lh);
        }
    
        pub fn as(self: Self, T: type) !T {
            return try std.fmt.parseInt(T, self.arg, 10);
        }
    };
    
};

// Export from 'src/profile.zig'
pub const profile = struct {
    pub fn now(io: std.Io) std.Io.Timestamp {
        return std.Io.Clock.now(.real, io);
    }
    
    const Timestamp = i128;
    
    const Measurement = struct {
        pub const Self = @This();
    
        name: ?[]const u8 = null,
        sum: Timestamp = 0,
        max: Timestamp = 0,
    };
    
    const Descriptor = struct {
        ix: usize,
        name: ?[]const u8 = null,
    };
    
    pub const Scope = struct {
        const Self = @This();
    
        a: std.mem.Allocator,
        io: std.Io,
    
        ix: usize = 0,
        start_ts: std.Io.Timestamp = undefined,
    
        measurements: []?Measurement = &.{},
        running: bool = false,
    
        pub fn init(self: *Self, max_measurements: usize) !void {
            self.deinit();
            self.measurements = try self.a.alloc(?Measurement, max_measurements);
            for (self.measurements) |*m|
                m.* = .{};
        }
    
        pub fn deinit(self: *Self) void {
            self.a.free(self.measurements);
            self.measurements = &.{};
        }
    
        pub fn start(self: *Self, desc: Descriptor) !void {
            self.running = true;
            try self.setup_(desc, now(self.io));
        }
    
        pub fn stop(self: *Self) !void {
            try self.mark(.{ .ix = self.ix });
            self.running = false;
        }
    
        pub fn mark(self: *Self, desc: Descriptor) !void {
            if (!self.running)
                return error.NotRunning;
    
            const now_ts = now(self.io);
    
            var m = self.measurements[self.ix].?;
            {
                const elapse_ns = self.start_ts.durationTo(now_ts).nanoseconds;
                m.sum += elapse_ns;
                m.max = @max(m.max, elapse_ns);
            }
            self.measurements[self.ix] = m;
    
            try self.setup_(desc, now_ts);
        }
    
        pub fn measurement(self: Self, ix: usize) !?Measurement {
            if (self.running)
                return error.StillRunning;
            return self.measurements[ix];
        }
    
        pub fn format(self: Self, w: *std.Io.Writer) !void {
            for (self.measurements, 0..) |maybe_measurement, ix| {
                if (maybe_measurement) |m| {
                    try w.print("[Measurement]", .{});
                    const Local = struct {
                        fn print(ts: Timestamp, desc: []const u8, ww: *std.Io.Writer) !void {
                            const a = @divFloor(ts, 1_000_000_000);
                            const b = ts - a * 1_000_000_000;
                            try ww.print("({s}:{}.{:0>9.9}s)", .{ desc, a, @as(u64, @intCast(b)) });
                        }
                    };
                    try Local.print(m.sum, "sum", w);
                    try Local.print(m.max, "max", w);
                    if (m.name) |name|
                        try w.print("(name:{s})", .{name});
                    try w.print("(ix:{})\n", .{ix});
                    try w.flush();
                }
            }
        }
    
        fn setup_(self: *Self, desc: Descriptor, now_ts: std.Io.Timestamp) !void {
            if (desc.ix >= self.measurements.len)
                return error.OutOfRange;
    
            if (self.measurements[desc.ix]) |*m| {
                if (desc.name) |name| {
                    if (m.name) |m_name| {
                        if (!std.mem.eql(u8, name, m_name))
                            return error.NameMismatch;
                    } else {
                        m.name = name;
                    }
                }
            } else {
                self.measurements[desc.ix] = Measurement{ .name = desc.name };
            }
    
            self.ix = desc.ix;
            self.start_ts = now_ts;
        }
    };
    
};

// Export from 'src/naft.zig'
pub const naft = struct {
    const Error = error{
        CouldNotCreateStdOut,
    };
    
    pub const Node = struct {
        const Self = @This();
    
        w: ?*std.Io.Writer,
    
        level: usize = 0,
        // Indicates if this Node already contains nested elements (Text, Node). This is used to add a closing '}' upon deinit().
        has_block: bool = false,
        // Indicates if this Node already contains a Node. This is used for deciding newlines etc.
        has_node: bool = false,
    
        // Helper to implement `fn format()` when `fn write()` is present
        pub fn write(v: anytype, w: *std.Io.Writer) void {
            var r = Node.root(w);
            defer r.deinit();
            v.write(&r);
        }
        pub fn write2(v: anytype, w: *std.Io.Writer, arg: anytype) void {
            var r = Node.root(w);
            defer r.deinit();
            v.write(&r, arg);
        }
    
        pub fn root(w: ?*std.Io.Writer) Node {
            return .{ .w = w, .has_block = true };
        }
        pub fn deinit(self: Self) void {
            if (self.level == 0)
                // The top-level block does not need any handling
                return;
    
            if (self.has_block) {
                if (self.has_node)
                    self.indent();
                self.print("}}\n", .{});
            } else {
                self.print("\n", .{});
            }
        }
    
        pub fn node(self: *Self, name: []const u8) Node {
            self.ensure_block(true);
            const n = Node{ .w = self.w, .level = self.level + 1 };
            n.indent();
            n.print("[{s}]", .{name});
            return n;
        }
        pub fn node2(self: *Self, name: []const u8, name2: []const u8) Node {
            self.ensure_block(true);
            const n = Node{ .w = self.w, .level = self.level + 1 };
            n.indent();
            n.print("[{s}:{s}]", .{ name, name2 });
            return n;
        }
    
        pub fn attr(self: *Self, key: []const u8, value: anytype) void {
            const T = @TypeOf(value);
    
            if (self.has_block) {
                std.debug.print("Attributes are not allowed anymore: block was already started\n", .{});
                return;
            }
    
            const str = switch (@typeInfo(T)) {
                // We assume that any .pointer can be printed as a string
                .pointer => "s",
                .@"struct" => if (@hasDecl(T, "format")) "f" else "any",
                else => "any",
            };
    
            self.print("({s}:{" ++ str ++ "})", .{ key, value });
        }
        pub fn attr1(self: *Self, value: anytype) void {
            if (self.has_block) {
                std.debug.print("Attributes are not allowed anymore: block was already started\n", .{});
                return;
            }
    
            const str = switch (@typeInfo(@TypeOf(value))) {
                // We assume that any .pointer can be printed as a string
                .pointer => "s",
                else => "any",
            };
    
            self.print("({" ++ str ++ "})", .{value});
        }
    
        pub fn text(self: *Self, str: []const u8) void {
            self.ensure_block(false);
            self.print("{s}", .{str});
        }
    
        fn ensure_block(self: *Self, is_node: bool) void {
            if (!self.has_block)
                self.print("{{", .{});
            self.has_block = true;
            if (is_node) {
                if (!self.has_node)
                    self.print("\n", .{});
                self.has_node = is_node;
            }
        }
    
        fn indent(self: Self) void {
            if (self.level > 1)
                for (0..self.level - 1) |_|
                    self.print("  ", .{});
        }
    
        fn print(self: Self, comptime fmtstr: []const u8, args: anytype) void {
            if (self.w) |io| {
                io.print(fmtstr, args) catch {};
                io.flush() catch {};
            } else {
                std.debug.print(fmtstr, args);
            }
        }
    };
    
};

// Export from 'src/util.zig'
pub const util = struct {
    pub fn baseType(comptime T: type) type {
        return switch (@typeInfo(T)) {
            .pointer => |p| baseType(p.child), // covers *T, []T, [*]T, [*c]T
            .array => |a| baseType(a.child), // [N]T
            .optional => |o| baseType(o.child), // ?T
            .vector => |v| baseType(v.child), // @Vector(N, T)
            else => T,
        };
    }
    
    pub fn baseTypeOf(v: anytype) type {
        return baseType(@TypeOf(v));
    }
    
    pub fn isUIntType(T: type) ?u16 {
        return switch (@typeInfo(T)) {
            .int => |info| if (info.signedness == std.builtin.Signedness.unsigned) info.bits else null,
            else => null,
        };
    }
    
    pub fn isIntType(T: type) ?u16 {
        return switch (@typeInfo(T)) {
            .int => |info| if (info.signedness == std.builtin.Signedness.signed) info.bits else null,
            else => null,
        };
    }
    
    pub fn isBoolType(T: type) bool {
        return switch (@typeInfo(T)) {
            .bool => true,
            else => false,
        };
    }
    
    pub fn isStringType(T: type) bool {
        const BaseT = baseType(T);
        if (BaseT != u8)
            return false;
        return switch (@typeInfo(T)) {
            .pointer => true, // covers *T, []T, [*]T, [*c]T
            .array => true, // [N]T
            else => false,
        };
    }
    pub fn isString(str: anytype) bool {
        const Str = @TypeOf(str);
        return isStringType(Str);
    }
    
    pub fn isEven(v: anytype) bool {
        return v % 2 == 0;
    }
    pub fn isOdd(v: anytype) bool {
        return v % 2 == 1;
    }
    
    pub fn arrayLenOf(T: type) usize {
        return switch (@typeInfo(T)) {
            .array => |a| a.len,
            else => @compileError("Expected T to be an array"),
        };
    }
    
};

// Export from 'src/comm.zig'
pub const comm = struct {
    // Sedes protocol that supports a meronomy
    // - Leafs are written as id-bytesize-value where id should odd and >= 3
    // - Composites are writter as id-body-close where id should be even and >= 2
    // - Ids and size are written as a VLC, big-endian, msbit indicates if a next byte will follow
    // - close == 1
    
    // &todo: Replace id arg for read/write funcs with comptime and check for its even/oddness
    
    // sw: SimpleWriter
    // - sw.writeAll()
    // sr: SimpleReader
    // - sr.readAll()
    // tw: TreeWriter
    // - tw.writeLeaf()
    // - tw.writeComposite()
    // tr: TreeReader
    // - tw.readLeaf()
    // - tw.readComposite()
    
    pub const Error = error{
        TooLarge,
        ExpectedId,
    };
    
    // An Id identifies the type/field that is being sedes within some parent context
    // 0/1 are reserved for internal use
    // Composites must be even, Leafs must be odd
    pub const Id = usize;
    pub const stop = 0;
    pub const close = 1;
    pub fn isLeaf(id: Id) bool {
        return util.isOdd(id) and id >= 3;
    }
    pub fn isComposite(id: Id) bool {
        return util.isEven(id) and id >= 2;
    }
    
    pub const TreeWriter = struct {
        const Self = @This();
    
        out: *std.Io.Writer,
    
        pub fn writeLeaf(self: Self, obj: anytype, id: Id) !void {
            const T = @TypeOf(obj);
            if (comptime util.isStringType(T)) {
                try self.writeLeaf(String{ .str = obj }, id);
            } else if (comptime util.isUIntType(T)) |_| {
                try self.writeLeaf(UInt{ .u = obj }, id);
            } else if (comptime util.isIntType(T)) |_| {
                try self.writeLeaf(Int{ .i = obj }, id);
            } else if (comptime util.isBoolType(T)) {
                try self.writeLeaf(Bool{ .b = obj }, id);
            } else {
                var counter = Counter{};
                try obj.writeLeaf(&counter.interface);
    
                if (!isLeaf(id))
                    std.debug.panic("Leaf '{s}' should have odd Id, not {},", .{ @typeName(T), id });
                try writeVLC(id, self.out);
                try writeVLC(counter.size, self.out);
                try obj.writeLeaf(self.out);
            }
        }
        pub fn writeComposite(self: Self, obj: anytype, id: Id) !void {
            if (!isComposite(id))
                std.debug.panic("Composite '{s}' should have even Id, not {},", .{ @typeName(@TypeOf(obj)), id });
            try writeVLC(id, self.out);
            try obj.writeComposite(self);
            try writeVLC(close, self.out);
    
            // &perf: maybe it is better to leave this to the caller for ultimate performance?
            try self.out.flush();
        }
    };
    
    pub const TreeReader = struct {
        const Self = @This();
        const Header = struct {
            id: Id,
            size: usize = 0,
        };
    
        in: *std.Io.Reader,
        header: ?Header = null,
    
        // Returns false if there is a Id mismatch
        pub fn readLeaf(self: *Self, obj: anytype, id: Id, ctx: anytype) !bool {
            const T = @TypeOf(obj.*);
            if (comptime util.isStringType(T)) {
                var string = String{};
                const ret = try self.readLeaf(&string, id, ctx);
                obj.* = string.str;
                return ret;
            } else if (comptime util.isUIntType(T)) |_| {
                var uint = UInt{};
                const ret = try self.readLeaf(&uint, id, ctx);
                obj.* = std.math.cast(T, uint.u) orelse return Error.TooLarge;
                return ret;
            } else if (comptime util.isIntType(T)) |_| {
                var int = Int{};
                const ret = try self.readLeaf(&int, id, ctx);
                obj.* = std.math.cast(T, int.i) orelse return Error.TooLarge;
                return ret;
            } else if (comptime util.isBoolType(T)) {
                var b = Bool{};
                const ret = try self.readLeaf(&b, id, ctx);
                obj.* = b.b;
                return ret;
            } else {
                const header = try self.readHeader();
    
                if (!isLeaf(header.id))
                    return false;
                if (id != header.id)
                    return false;
    
                const size = header.size;
                self.header = null;
    
                try obj.readLeaf(size, self.in, ctx);
    
                return true;
            }
        }
    
        // Returns false if there is a Id mismatch
        pub fn readComposite(self: *Self, obj: anytype, id: Id) !bool {
            {
                const header = try self.readHeader();
    
                if (!isComposite(header.id)) {
                    std.debug.print("Expected composite, received {}\n", .{header.id});
                    return false;
                }
                if (id != header.id) {
                    std.debug.print("Expected {}, found {}\n", .{ id, header.id });
                    return false;
                }
                self.header = null;
            }
    
            try obj.readComposite(self);
    
            {
                const header = try self.readHeader();
                if (header.id != close) {
                    std.debug.print("Expected close ({}), found {}\n", .{ close, header.id });
                    return false;
                }
                self.header = null;
            }
    
            return true;
        }
    
        pub fn readHeader(self: *Self) !Header {
            if (self.header) |header|
                return header;
    
            const id = try readVLC(Id, self.in);
            const size = if (isLeaf(id)) try readVLC(usize, self.in) else 0;
            const header = Header{ .id = id, .size = size };
            self.header = header;
            return header;
        }
    
        pub fn isClose(self: *Self) !bool {
            const header = try self.readHeader();
            return header.id == close;
        }
    };
    
    // Util for working with a SimpleWriter
    pub fn writeUInt(u: anytype, io: *std.Io.Writer) !void {
        const T = @TypeOf(u);
        const len = (@bitSizeOf(T) - @clz(u) + 7) / 8;
        var buffer: [@sizeOf(u128)]u8 = undefined;
        var uu: u128 = u;
        for (0..len) |ix| {
            buffer[len - ix - 1] = @truncate(uu);
            uu >>= 8;
        }
        try io.writeAll(buffer[0..len]);
    }
    pub fn readUInt(T: type, size: usize, io: *std.Io.Reader) !T {
        if (size > @sizeOf(T))
            return Error.TooLarge;
        var buffer: [@sizeOf(T)]u8 = undefined;
        const slice = buffer[0..size];
        try io.readSliceAll(slice);
        var u: T = 0;
        for (slice) |byte| {
            if (@sizeOf(T) > 1)
                u <<= 8;
            u |= @as(T, byte);
        }
        return u;
    }
    
    pub fn writeInt(i: anytype, io: *std.Io.Writer) !void {
        const ii: i128 = @intCast(i);
        var uu: u128 = @bitCast(ii);
    
        const cl = if (ii >= 0) @clz(uu) else @clz(~uu);
        const len = (@bitSizeOf(u128) - cl) / 8 + 1;
    
        var buffer: [@sizeOf(u128)]u8 = undefined;
        for (0..len) |ix| {
            buffer[len - ix - 1] = @truncate(uu);
            uu >>= 8;
        }
        try io.writeAll(buffer[0..len]);
    }
    pub fn readInt(T: type, size: usize, io: *std.Io.Reader) !T {
        if (size > @bitSizeOf(u128))
            return Error.TooLarge;
        var buffer: [@sizeOf(u128)]u8 = undefined;
        const slice = buffer[0..size];
        try io.readSliceAll(slice);
        var u: u128 = 0;
        if (slice.len > 0 and slice[0] >= 128)
            // Sign extension for two's complement
            u = ~u;
        for (slice) |byte| {
            u <<= 8;
            u |= @as(u128, byte);
        }
        const i: i128 = @bitCast(u);
        return @intCast(i);
    }
    
    pub fn writeVLC(u: anytype, io: *std.Io.Writer) !void {
        var uu: u128 = u;
        const max_byte_count = (@bitSizeOf(@TypeOf(uu)) + 6) / 7;
    
        var buffer: [max_byte_count]u8 = undefined;
        const len = @max((@bitSizeOf(@TypeOf(uu)) - @clz(uu) + 6) / 7, 1);
        for (0..len) |ix| {
            const data: u7 = @truncate(uu);
            uu >>= 7;
    
            const msbit: u8 = if (ix == 0) 0x00 else 0x80;
    
            buffer[len - ix - 1] = msbit | @as(u8, data);
        }
    
        try io.writeAll(buffer[0..len]);
    }
    // Note: If reading a VLC of type T fails (eg., due to size constraint), there is no roll-back on 'sr'
    pub fn readVLC(T: type, io: *std.Io.Reader) !T {
        var uu: u128 = 0;
        const max_byte_count = (@bitSizeOf(@TypeOf(uu)) + 6) / 7;
        for (0..max_byte_count) |ix| {
            var ary: [1]u8 = undefined;
            try io.readSliceAll(&ary);
            const byte = ary[0];
            const data: u7 = @truncate(byte);
            uu <<= 7;
            uu |= @as(u128, data);
    
            // Check msbit to see if we need to continue
            const msbit = byte >> 7;
            if (msbit == 0)
                break;
    
            if (ix + 1 == max_byte_count)
                return Error.TooLarge;
        }
        return std.math.cast(T, uu) orelse return Error.TooLarge;
    }
    
    // SimpleWriter that counts the byte size of a leaf
    const Counter = struct {
        const Self = @This();
        const vtable: std.Io.Writer.VTable = .{ .drain = drain };
    
        size: usize = 0,
        interface: std.Io.Writer = .{ .vtable = &vtable, .buffer = &.{} },
    
        pub fn writeAll(self: *Self, ary: []const u8) !void {
            self.size += ary.len;
        }
    
        fn drain(w: *std.Io.Writer, data: []const []const u8, _: usize) std.Io.Writer.Error!usize {
            const self: *Counter = @fieldParentPtr("interface", w);
            self.size += data[0].len;
            return data[0].len;
        }
    };
    
    // Wrapper classes for primitives to support obj.writeLeaf()
    const String = struct {
        const Self = @This();
        str: []const u8 = &.{},
        fn writeLeaf(self: Self, io: *std.Io.Writer) !void {
            try io.writeAll(self.str);
        }
        fn readLeaf(self: *Self, size: usize, io: *std.Io.Reader, a: std.mem.Allocator) !void {
            const slice = try a.alloc(u8, size);
            try io.readSliceAll(slice);
            self.str = slice;
        }
    };
    const UInt = struct {
        const Self = @This();
        u: u128 = 0,
        fn writeLeaf(self: Self, io: *std.Io.Writer) !void {
            try writeUInt(self.u, io);
        }
        fn readLeaf(self: *Self, size: usize, io: *std.Io.Reader, _: void) !void {
            self.u = try readUInt(@TypeOf(self.u), size, io);
        }
    };
    const Int = struct {
        const Self = @This();
        i: i128 = 0,
        fn writeLeaf(self: Self, io: *std.Io.Writer) !void {
            try writeInt(self.i, io);
        }
        fn readLeaf(self: *Self, size: usize, io: *std.Io.Reader, _: void) !void {
            self.i = try readInt(@TypeOf(self.i), size, io);
        }
    };
    const Bool = struct {
        const Self = @This();
        b: bool = false,
        fn writeLeaf(self: Self, io: *std.Io.Writer) !void {
            const u: u8 = if (self.b) 1 else 0;
            try writeUInt(u, io);
        }
        fn readLeaf(self: *Self, size: usize, io: *std.Io.Reader, _: void) !void {
            const u = try readUInt(u8, size, io);
            self.b = if (u == 0) false else true;
        }
    };
    
};

// Export from 'src/pipe.zig'
pub const pipe = struct {
    pub const Pipe = struct {
        const Self = @This();
        const reader_vtable: std.Io.Reader.VTable = .{
            .stream = stream,
        };
        const writer_vtable: std.Io.Writer.VTable = .{
            .drain = drain,
        };
        const Intern = struct {
            io: std.Io,
            buffer: []u8,
            head: usize = 0,
            len: usize = 0,
            mutex: std.Io.Mutex = .init,
            cond: std.Io.Condition = .init,
            data: [2][]u8 = undefined,
    
            fn isEmpty(i: @This()) bool {
                return i.len == 0;
            }
            fn is_full(i: @This()) bool {
                return i.len == i.buffer.len;
            }
    
            fn first(i: @This()) []const u8 {
                const len = @min(i.len, i.buffer.len - i.head);
                return i.buffer[i.head .. i.head + len];
            }
            fn second(i: @This()) []const u8 {
                const end = i.head + i.len;
                if (end <= i.buffer.len)
                    return &.{};
                const len = end - i.buffer.len;
                return i.buffer[0..len];
            }
            fn used(i: *Intern) []const []u8 {
                if (i.len == 0) {
                    // Buffer is empty
                    // Set head to 0 to optimize placement
                    i.head = 0;
                    return i.data[0..0];
                } else if (i.len == i.buffer.len) {
                    // Buffer is full
                    i.data[0] = i.buffer;
                    return i.data[0..1];
                } else if (i.head + i.len <= i.buffer.len) {
                    // Buffer is contiguous
                    i.data[0] = i.buffer[i.head .. i.head + i.len];
                    return i.data[0..1];
                } else {
                    // Buffer wraps over end
                    i.data[0] = i.buffer[i.head..];
                    i.data[1] = i.buffer[0 .. i.len - (i.buffer.len - i.head)];
                    return i.data[0..2];
                }
            }
            fn unused(i: *Intern) []const []u8 {
                if (i.len == 0) {
                    // Buffer is empty: unused is the full buffer
                    // Set head to 0 to optimize placement
                    i.head = 0;
                    i.data[0] = i.buffer;
                    return i.data[0..1];
                } else if (i.len == i.buffer.len) {
                    // Buffer is full: unused is empty
                    return i.data[0..0];
                } else if (i.head + i.len < i.buffer.len) {
                    // Buffer has unused space after
                    if (i.head == 0) {
                        // and no unused space in front
                        i.data[0] = i.buffer[i.head + i.len ..];
                        return i.data[0..1];
                    } else {
                        // and unused space in front
                        i.data[0] = i.buffer[i.head + i.len ..];
                        i.data[1] = i.buffer[0..i.head];
                        return i.data[0..2];
                    }
                } else {
                    // Unused buffer is contiguous and runs till i.head
                    const len = i.buffer.len - i.len;
                    i.data[0] = i.buffer[i.head - len .. i.head];
                    return i.data[0..1];
                }
            }
        };
    
        writer: std.Io.Writer,
        intern: Intern,
        reader: std.Io.Reader,
    
        pub fn init(io: std.Io, wb: []u8, ib: []u8, rb: []u8) Self {
            return Self{
                .writer = .{
                    .vtable = &writer_vtable,
                    .buffer = wb,
                },
                .intern = Intern{
                    .io = io,
                    .buffer = ib,
                },
                .reader = .{
                    .vtable = &reader_vtable,
                    .buffer = rb,
                    .seek = 0,
                    .end = 0,
                },
            };
        }
        pub fn deinit(self: *Self) void {
            _ = self;
        }
    
        pub fn format(self: Self, w: *std.Io.Writer) !void {
            try w.print(
                \\[Pipe]{{
                \\    [Writer](end:{}){{{s}}}
                \\    [Intern](head:{})(len:{}){{{s}{s}}}
                \\    [Reader](seek:{})(end:{}){{{s}}}
                \\}}
                \\
            ,
                .{
                    self.writer.end,
                    self.writer.buffer[0..self.writer.end],
    
                    self.intern.head,
                    self.intern.len,
                    self.intern.first(),
                    self.intern.second(),
    
                    self.reader.seek,
                    self.reader.end,
                    self.reader.buffer[self.reader.seek..self.reader.end],
                },
            );
        }
    
        fn drain(w: *std.Io.Writer, data: []const []const u8, splat: usize) !usize {
            _ = splat;
    
            const p: *Pipe = @fieldParentPtr("writer", w);
            var intern = &p.intern;
    
            const copy_from_buffer = w.end > 0;
            var src = if (copy_from_buffer) w.buffer[0..w.end] else data[0];
            const orig_src_len = src.len;
    
            {
                intern.mutex.lock(intern.io) catch {};
                defer intern.mutex.unlock(intern.io);
    
                while (intern.is_full()) {
                    intern.cond.wait(intern.io, &intern.mutex) catch {};
                }
    
                // Copy `src` into intern
                for (intern.unused()) |dst| {
                    const count = @min(dst.len, src.len);
                    @memcpy(dst[0..count], src[0..count]);
                    intern.len += count;
                    src = src[count..];
                }
    
                if (copy_from_buffer) {
                    // Move the remainder to the front, if any
                    if (src.len > 0) {
                        @memmove(w.buffer[0..src.len], src);
                    }
                    w.end = src.len;
                }
            }
    
            intern.cond.signal(intern.io);
    
            return if (copy_from_buffer) 0 else orig_src_len - src.len;
        }
    
        fn stream(r: *std.Io.Reader, _: *std.Io.Writer, limit: std.Io.Limit) !usize {
            _ = limit;
    
            const p: *Pipe = @fieldParentPtr("reader", r);
            var intern = &p.intern;
    
            {
                intern.mutex.lock(intern.io) catch {};
                defer intern.mutex.unlock(intern.io);
    
                while (intern.isEmpty()) {
                    intern.cond.wait(intern.io, &intern.mutex) catch {};
                }
    
                if (r.seek == r.end) {
                    // All buffered data was read: reset the internal pointers to maximize read buffer size
                    r.seek = 0;
                    r.end = 0;
                }
    
                var dst = r.buffer[r.end..];
    
                // Copy internal data to r.buffer
                for (intern.used()) |src| {
                    const count = @min(dst.len, src.len);
                    @memcpy(dst[0..count], src[0..count]);
                    dst = dst[count..];
                    r.end += count;
                    intern.head += count;
                    intern.len -= count;
                }
                if (intern.head >= intern.buffer.len) {
                    intern.head -= intern.buffer.len;
                }
            }
    
            intern.cond.signal(intern.io);
    
            return 0;
        }
    };
    
};

// Export from 'src/fs.zig'
pub const fs = struct {
    pub const Error = error{
        BufferTooSmall,
        CouldNotFindHome,
        CouldNotReadAll,
    };
    
    pub const Path = struct {
        const Self = @This();
        pub const max_len = std.fs.max_path_bytes;
    
        buffer: [Self.max_len]u8 = undefined,
        len: usize = 0,
    
        pub fn set(self: *Self, str: []const u8) !void {
            if (str.len > max_len)
                return Error.BufferTooSmall;
            self.len = str.len;
            @memmove(self.buffer[0..self.len], str);
        }
    
        // Use env.envmap
        pub fn home(envmap: *const std.process.Environ.Map) !Self {
            const name = if (builtin.os.tag == .windows) "USERPROFILE" else "HOME";
            const value = envmap.get(name) orelse return error.CouldNotFindHome;
    
            var res = Self{};
    
            if (value.len > max_len)
                return error.BufferTooSmall;
            res.len = value.len;
    
            @memmove(res.buffer[0..res.len], value);
            return res;
        }
    
        pub fn cwd(io: std.Io) !Self {
            var rv: Self = .{};
            rv.len = try std.process.currentPath(io, &rv.buffer);
            return rv;
        }
    
        pub fn add(self: *Self, part: []const u8) !void {
            if (self.len + 1 + part.len > max_len)
                return Error.BufferTooSmall;
            if (self.len > 0) {
                self.buffer[self.len] = '/';
                self.len += 1;
            }
            @memmove(self.buffer[self.len .. self.len + part.len], part);
            self.len += part.len;
        }
    
        pub fn path(self: *const Self) []const u8 {
            return self.buffer[0..self.len];
        }
    
        pub fn exists(self: *const Self, io: std.Io) bool {
            const file = std.Io.Dir.openFileAbsolute(io, self.path(), .{}) catch return false;
            defer file.close(io);
            return true;
        }
    
        pub fn read(self: *const Self, io: std.Io, a: std.mem.Allocator) ![]u8 {
            const file = try std.Io.Dir.openFileAbsolute(io, self.path(), .{});
            defer file.close(io);
            const stat = try file.stat(io);
            const content = try a.alloc(u8, stat.size);
            const size = try file.readPositionalAll(io, content, 0);
            if (size != stat.size)
                return error.CouldNotReadAll;
            return content;
        }
        pub fn readSentinel(self: *const Self, io: std.Io, a: std.mem.Allocator) ![:0]u8 {
            const file = try std.Io.Dir.openFileAbsolute(io, self.path(), .{});
            defer file.close(io);
            const stat = try file.stat(io);
            const content = try a.alloc(u8, stat.size + 1);
            const size = try file.readPositionalAll(io, content[0..stat.size], 0);
            if (size != stat.size)
                return error.CouldNotReadAll;
            content[stat.size] = 0;
            return content[0..stat.size :0];
        }
    };
    
    pub fn cwdPathAlloc(io: std.Io, a: std.mem.Allocator, maybe_part: ?[]const u8) ![:0]u8 {
        return try std.Io.Dir.cwd().realPathFileAlloc(io, maybe_part orelse ".", a);
    }
    
    pub fn isDirectory(io: std.Io, path: []const u8) bool {
        const err_dir =
            if (std.fs.path.isAbsolute(path))
                std.Io.Dir.openDirAbsolute(io, path, .{})
            else
                std.Io.Dir.cwd().openDir(io, path, .{});
        return if (err_dir) |_| true else |_| false;
    }
    
    pub fn deleteTree(io: std.Io, path: []const u8) !void {
        if (std.fs.path.isAbsolute(path)) {
            var dir = try std.Io.Dir.openDirAbsolute(io, path, .{});
            defer dir.close(io);
            try dir.deleteTree(io, ".");
        } else try std.Io.Dir.cwd().deleteTree(io, path);
    }
    
};

// Export from 'src/fmt.zig'
pub const fmt = struct {
    pub const Iso = struct {
        const T = u128;
    
        v: T,
        nano: bool = false,
    
        pub fn format(self: @This(), w: *std.Io.Writer) !void {
            if (self.nano)
                try self.format_(w, 1_000_000_000_000_000_000, &[_][]const u8{ "G", "M", "k", "_", "m", "u", "n" })
            else
                try self.format_(w, 1_000_000_000_000, &[_][]const u8{ "T", "G", "M", "k", "" });
        }
        pub fn format_(self: @This(), w: *std.Io.Writer, dd: T, postfixes: []const []const u8) !void {
            var d = dd;
    
            var v = self.v;
            var first: bool = true;
            for (postfixes, 0..) |postfix, ix0| {
                const last = ix0 + 1 == postfixes.len;
    
                const n = v / d;
                const r = v % d;
    
                if (n > 0 or !first or last) {
                    if (first)
                        try w.print("{}{s}", .{ n, postfix })
                    else
                        try w.print("{:0>3}{s}", .{ n, postfix });
                    first = false;
                }
    
                v = r;
                d /= 1000;
            }
        }
    };
    
    pub fn iso(v: anytype, nano: bool) Iso {
        return .{
            .v = @intCast(v),
            .nano = nano,
        };
    }
    
};

// Export from 'src/flush.zig'
pub const flush = struct {
    pub fn print(w: *std.Io.Writer, comptime fmt_str: []const u8, args: anytype) !void {
        try w.print(fmt_str, args);
        try w.flush();
    }
};
