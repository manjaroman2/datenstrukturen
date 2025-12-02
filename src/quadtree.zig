const std = @import("std");

const Alloc = std.mem.Allocator;

const errors = error{
    AlreadySubdivided,
    EndOfTree,
    OperationOnlyValidAtRoot,
    InvalidType,
    InsertionFailure,
};

const Point = struct {
    x: i32,
    y: i32,

    pub fn generateUniform(alloc: Alloc, aabb: AABB, n: u64) ![]Point {
        var points: []Point = try alloc.alloc(Point, n);

        var prng = std.Random.DefaultPrng.init(blk: {
            var seed: u64 = 0;
            try std.posix.getrandom(std.mem.asBytes(&seed));
            break :blk seed;
        });
        const rand = prng.random();

        for (0..n) |i| {
            const x = rand.intRangeAtMost(i32, aabb.l, aabb.r);
            const y = rand.intRangeAtMost(i32, aabb.b, aabb.t);
            points[i] = .{ .x = x, .y = y };
        }

        return points;
    }
};

const AABB = struct {
    const Self = @This();
    l: i32,
    r: i32,
    b: i32,
    t: i32,
    width: i32,
    height: i32,

    pub fn init(l: i32, r: i32, b: i32, t: i32) @This() {
        return .{ .l = l, .r = r, .b = b, .t = t, .width = r - l, .height = t - b };
    }

    pub fn containsPoint(self: *Self, point: Point) bool {
        return (point.x >= self.l and point.x <= self.r and point.y >= self.b and point.y <= self.t);
    }

    pub fn containsT(self: *Self, point: Point) bool {
        return self.containsPoint(point);
    }

    pub fn subdivide(self: *Self, i: usize) AABB {
        const mid_x = self.l + @divFloor(self.width, 2);
        const mid_y = self.b + @divFloor(self.height, 2);

        const is_right = (i & 0b1) == 1;
        const is_top = (i >> 1) == 1;

        return AABB.init(
            if (is_right) mid_x else self.l,
            if (is_right) self.r else mid_x,
            if (is_top) mid_y else self.b,
            if (is_top) self.t else mid_y,
        );
    }

    // pub fn subdivide(self: *Self, i: usize) AABB {
    //     const widthDiv2 = @divFloor(self.width, 2);
    //     const heightDiv2 = @divFloor(self.height, 2);
    //     const childAABB: AABB = .init(
    //         self.l + @as(u2, @intCast(i & 0b1)) * widthDiv2,
    //         self.l + (1 + @as(u2, @intCast(i & 0b1))) * widthDiv2,
    //         self.b + @as(u2, @intCast((i >> 1) & 0b1)) * heightDiv2,
    //         self.b + (1 + @as(u2, @intCast((i >> 1) & 0b1))) * heightDiv2,
    //     );
    //     return childAABB;
    // }
};

pub fn Node(comptime T: type, comptime Q: type, comptime capacity: u4, comptime keyType: type) !type {
    if (!@hasDecl(Q, "subdivide") or !@hasDecl(Q, "containsT")) {
        return errors.InvalidType;
    }
    if (@typeInfo(keyType).int.signedness == .signed) {
        return errors.InvalidType;
    }
    return struct {
        const Self = @This();
        alloc: Alloc,
        key: keyType,
        depth: u6,

        children: [4]*Self,
        hasChildren: bool,

        items: [capacity]T,
        size: u4,

        aabb: Q,

        pub fn initRoot(alloc: Alloc, aabb: Q) !Self {
            return try Self.init(alloc, 0, 0, aabb);
        }

        pub fn init(alloc: Alloc, key: keyType, depth: u6, aabb: Q) !Self {
            return Self{
                .alloc = alloc,
                .key = key,
                .depth = depth,
                .children = undefined,
                .hasChildren = false,
                .items = undefined,
                .size = 0,
                .aabb = aabb,
            };
        }

        pub fn append(self: *Self, item: T) !bool {
            if (!self.aabb.containsT(item))
                return false;

            if (self.hasChildren) {
                for (self.children) |child| {
                    if (try child.append(item)) return true;
                }
                return errors.InsertionFailure;
            } else {
                if (self.size >= self.items.len) {
                    try self.subdivide();
                    for (self.children) |child| {
                        if (try child.append(item)) return true;
                    }
                    return errors.InsertionFailure;
                } else {
                    self.items[self.size] = item;
                    self.size += 1;
                    return true;
                }
            }
        }

        pub fn subdivide(self: *Self) !void {
            if (self.hasChildren) return errors.AlreadySubdivided;

            var checklist = try self.alloc.alloc(bool, self.size);
            defer self.alloc.free(checklist);
            @memset(checklist, false);

            for (0..4) |i| {
                // const shift_amount: u8 = @intCast(2 * self.depth);
                // const key = self.key | (@as(keyType, i) << shift_amount);
                const key = self.key | (i << (2 * self.depth));

                const child = try self.alloc.create(Self);

                child.* = try Self.init(
                    self.alloc,
                    key,
                    self.depth + 1,
                    self.aabb.subdivide(i),
                );

                for (0..self.size) |j| {
                    if (!checklist[j]) {
                        if (child.aabb.containsT(self.items[j])) {
                            child.items[child.size] = self.items[j];
                            child.size += 1;
                            checklist[j] = true;
                        }
                    }
                }
                self.children[i] = child;
            }
            self.size = 0;
            self.hasChildren = true;
        }

        pub fn depthFromHere(self: *Self) u6 {
            var cur = self;
            var d: u6 = 0;
            while (cur.hasChildren) {
                cur = cur.children[0];
                d += 1;
            }
            return d;
        }

        pub fn get(self: *Self, key: keyType, depth: u6) !*Self {
            if (self.depth > 0) {
                return errors.OperationOnlyValidAtRoot;
            }
            if (depth > self.depthFromHere()) {
                return errors.EndOfTree;
            }

            var cur = self;
            var k = key;
            var d = depth;

            while (d > 0) : (d -= 1) {
                const idx: u2 = @intCast(k & 3);
                cur = cur.children[idx];
                k >>= 2;
            }

            return cur;
        }

        pub fn print(self: *Self) void {
            if (self.depth == 0) {
                std.debug.print("root ", .{});
            } else {
                std.debug.print("{[space]s:>>[width]}", .{ .space = "", .width = self.depth });
                std.debug.print("{b:0>[width]} ", .{ .value = self.key, .width = self.depth * 2 });
            }
            std.debug.print("{} {}\n", .{ self.aabb, self.size });
            if (self.hasChildren) {
                for (self.children) |child| {
                    child.print();
                }
            }
        }
    };
}

pub fn main() !void {
    std.debug.print("\n", .{});

    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const NodeU32 = try Node(Point, AABB, 8, u1024);
    const rootAABB: AABB = .init(0, 500, 0, 500);
    var root = try NodeU32.initRoot(alloc, rootAABB);

    for (try Point.generateUniform(alloc, rootAABB, 1 << 12)) |point| {
        _ = try root.append(point);
    }
    root.print();
}
