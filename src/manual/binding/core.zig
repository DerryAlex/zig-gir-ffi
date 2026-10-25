const core = @This();
const std = @import("std");
const assert = std.debug.assert;
const GLib = @import("GLib.zig");
const GObject = @import("GObject.zig");

const _type = @import("core/type.zig");
// glib type
pub const Type = _type.Type;
// glib builtin types
pub const List = _type.List;
pub const SList = _type.SList;
pub const Array = _type.Array;
pub const PtrArray = _type.PtrArray;
pub const HashTable = _type.HashTable;

const _cast = @import("core/cast.zig");
pub const isA = _cast.isA;
pub const upCast = _cast.upCast;
pub const downCast = _cast.downCast;
pub const dynamicCast = _cast.dynamicCast;
pub const unsafeCast = _cast.unsafeCast;

const _value = @import("core/value.zig");
pub const Value = _value.Value;

const _closure = @import("core/closure.zig");
pub const Closure = _closure.Closure;

const _property = @import("core/property.zig");
pub const Property = _property.Property;

const _signal = @import("core/signal.zig");
pub const Signal = _signal.Signal;
pub const SimpleSignal = _signal.SimpleSignal;
pub const HandlerId = _signal.HandlerId;

/// Inherits from Self.Parent
pub fn Extend(comptime Self: type) type {
    return struct {
        /// Converts to base type T
        pub fn into(self: *Self, comptime T: type) *T {
            return upCast(T, self);
        }

        /// Converts to derived type T
        pub fn tryInto(self: *Self, comptime T: type) ?*T {
            return downCast(T, self);
        }

        /// Converted from derived type
        ///
        /// Safety: It is the caller's responsibility to ensure that the cast is legal.
        pub fn from(object: anytype) *Self {
            const O = std.meta.Child(@TypeOf(object));
            if (comptime isA(Self)(O)) {
                return upCast(Self, object);
            } else if (comptime isA(O)(Self)) {
                return downCast(Self, object).?;
            } else {
                @compileError(std.fmt.comptimePrint("{s} cannot be cast to {s}", .{ @typeName(O), @typeName(Self) }));
            }
        }

        /// Returns the class of a given object
        pub fn getClass(self: *Self, comptime Object: type) *Object.Class {
            const instance = unsafeCast(GObject.TypeInstance, upCast(Object, self));
            const class = instance.g_class.?;
            return unsafeCast(Object.Class, class);
        }

        /// Returns the parent class of a given object
        pub fn getParentClass(self: *Self, comptime Object: type) *Object.Class {
            const instance = unsafeCast(GObject.TypeInstance, upCast(Object, self));
            const class = instance.g_class.?;
            const p_class = class.peekParent();
            return unsafeCast(Object.Class, p_class);
        }

        /// Returns the interface of a given instance
        pub fn getIface(self: *Self, comptime Interface: type) *Interface.Class {
            const instance = unsafeCast(GObject.TypeInstance, upCast(Interface, self));
            const class = instance.g_class.?;
            const interface = GObject.TypeInterface.peek(class, .from(Interface)).?;
            return unsafeCast(Interface.Class, interface);
        }
    };
}

// ----------------
// ABI check begin

fn isHandle(comptime T: std.builtin.Type) bool {
    if (T != .pointer) return false;
    const child = @typeInfo(T.pointer.child);
    if (child != .@"struct") return false;
    const fields = child.@"struct".field_types;
    return fields.len == 1 and fields[0] == c_int;
}

fn functionType(comptime T: type) type {
    const info = @typeInfo(T);
    return switch (info) {
        .optional => functionType(info.optional.child),
        .pointer => if (@typeInfo(info.pointer.child) == .@"fn")
            info.pointer.child
        else
            @compileError(std.fmt.comptimePrint("expected a function pointer, found {s}", .{@typeName(T)})),
        .@"fn" => T,
        else => @compileError(std.fmt.comptimePrint("expected a function pointer, found {s}", .{@typeName(T)})),
    };
}

pub fn abiFunctionParamCount(comptime T: type) usize {
    return @typeInfo(functionType(T)).@"fn".param_types.len;
}

pub fn abiFunctionIsVarArgs(comptime T: type) bool {
    return @typeInfo(functionType(T)).@"fn".attrs.varargs;
}

pub fn abiFunctionIsC(comptime T: type) bool {
    return std.meta.eql(@typeInfo(functionType(T)).@"fn".attrs.@"callconv", .c);
}

pub fn abiFunctionReturnType(comptime T: type) type {
    return @typeInfo(functionType(T)).@"fn".return_type.?;
}

pub fn abiFunctionParamType(comptime T: type, comptime index: usize) type {
    return @typeInfo(functionType(T)).@"fn".param_types[index].?;
}

pub fn expectAbiFunction(comptime T: type, comptime param_count: usize, comptime is_var_args: bool) !void {
    const actual_param_count = abiFunctionParamCount(T);
    const actual_var_args = abiFunctionIsVarArgs(T);
    if (!abiFunctionIsC(T)) {
        std.debug.print("ABI mismatch: {s} does not use the C calling convention\n", .{@typeName(T)});
        return error.AbiMismatch;
    }
    if (actual_param_count != param_count) {
        std.debug.print(
            "ABI mismatch: expected {d} parameters, found {d} in {s}\n",
            .{ param_count, actual_param_count, @typeName(T) },
        );
        return error.AbiMismatch;
    }
    if (actual_var_args != is_var_args) {
        std.debug.print(
            "ABI mismatch: expected varargs={}, found varargs={} in {s}\n",
            .{ is_var_args, actual_var_args, @typeName(T) },
        );
        return error.AbiMismatch;
    }
}

pub fn expectAbiCompatible(comptime actual: type, comptime expected: type) !void {
    if (comptime isAbiCompatible(actual, expected)) return;
    std.debug.print(
        "ABI mismatch: {s} is not compatible with {s}\n",
        .{ @typeName(actual), @typeName(expected) },
    );
    return error.AbiMismatch;
}

/// Returns whether two types have compatible C ABI representations.
pub fn isAbiCompatible(comptime U: type, comptime V: type) bool {
    var typeinfo_u = @typeInfo(U);
    var typeinfo_v = @typeInfo(V);

    if (typeinfo_u == .@"opaque" or typeinfo_v == .@"opaque") return true;
    if (typeinfo_u == .@"struct" and @sizeOf(U) == 0 and @hasField(U, "skip_zig_test")) return true;
    if (typeinfo_v == .@"struct" and @sizeOf(V) == 0 and @hasField(V, "skip_zig_test")) return true;

    if (typeinfo_u == .noreturn) typeinfo_u = @typeInfo(void);
    if (typeinfo_v == .noreturn) typeinfo_v = @typeInfo(void);

    if (typeinfo_u == .optional and @typeInfo(typeinfo_u.optional.child) == .pointer) {
        typeinfo_u = @typeInfo(typeinfo_u.optional.child);
    }
    if (typeinfo_v == .optional and @typeInfo(typeinfo_v.optional.child) == .pointer) {
        typeinfo_v = @typeInfo(typeinfo_v.optional.child);
    }

    if (typeinfo_u == .pointer and typeinfo_u.pointer.size == .one and @typeInfo(typeinfo_u.pointer.child) == .array) {
        typeinfo_u = @typeInfo([*]@typeInfo(typeinfo_u.pointer.child).array.child);
    }
    if (typeinfo_v == .pointer and typeinfo_v.pointer.size == .one and @typeInfo(typeinfo_v.pointer.child) == .array) {
        typeinfo_v = @typeInfo([*]@typeInfo(typeinfo_v.pointer.child).array.child);
    }

    if (typeinfo_u == .@"enum") typeinfo_u = @typeInfo(typeinfo_u.@"enum".tag_type);
    if (typeinfo_v == .@"enum") typeinfo_v = @typeInfo(typeinfo_v.@"enum".tag_type);
    if (typeinfo_u == .@"struct" and typeinfo_u.@"struct".layout == .@"packed") {
        typeinfo_u = @typeInfo(typeinfo_u.@"struct".backing_integer.?);
    }
    if (typeinfo_v == .@"struct" and typeinfo_v.@"struct".layout == .@"packed") {
        typeinfo_v = @typeInfo(typeinfo_v.@"struct".backing_integer.?);
    }

    if (typeinfo_u == .bool) typeinfo_u = @typeInfo(c_int);
    if (typeinfo_v == .bool) typeinfo_v = @typeInfo(c_int);

    if (isHandle(typeinfo_u) and typeinfo_v == .int) return true;
    if (isHandle(typeinfo_v) and typeinfo_u == .int) return true;

    if (@as(std.builtin.TypeId, typeinfo_u) != @as(std.builtin.TypeId, typeinfo_v)) return false;

    switch (typeinfo_u) {
        .type, .void, .bool, .comptime_float, .comptime_int => return true,
        .int => {
            const intinfo_u = typeinfo_u.int;
            const intinfo_v = typeinfo_v.int;
            if (intinfo_u.bits != intinfo_v.bits) return false;
            if (intinfo_u.signedness != intinfo_v.signedness) {
                // C char and flag types may be represented as either signed or unsigned.
                if (intinfo_u.bits != 8 and intinfo_u.bits != 32) return false;
            }
            return true;
        },
        .float => return typeinfo_u.float.bits == typeinfo_v.float.bits,
        .pointer => {
            const pointerinfo_u = typeinfo_u.pointer;
            const pointerinfo_v = typeinfo_v.pointer;
            if (pointerinfo_u.size != .c and pointerinfo_v.size != .c) {
                var has_anyopaque = false;
                if (pointerinfo_u.size == .one and @typeInfo(pointerinfo_u.child) == .@"opaque") has_anyopaque = true;
                if (pointerinfo_v.size == .one and @typeInfo(pointerinfo_v.child) == .@"opaque") has_anyopaque = true;
                if (!has_anyopaque) {
                    if (pointerinfo_u.size != pointerinfo_v.size) return false;
                    if ((pointerinfo_u.sentinel() == null) != (pointerinfo_v.sentinel() == null)) return false;
                }
            } else if (pointerinfo_u.size == .slice or pointerinfo_v.size == .slice) {
                return false;
            }
            return isAbiCompatible(pointerinfo_u.child, pointerinfo_v.child);
        },
        .array => {
            const arrayinfo_u = typeinfo_u.array;
            const arrayinfo_v = typeinfo_v.array;
            return arrayinfo_u.len == arrayinfo_v.len and isAbiCompatible(arrayinfo_u.child, arrayinfo_v.child);
        },
        .@"struct" => return typeinfo_u.@"struct".layout == typeinfo_v.@"struct".layout and
            @sizeOf(U) == @sizeOf(V) and
            @alignOf(U) == @alignOf(V),
        .optional => return isAbiCompatible(typeinfo_u.optional.child, typeinfo_v.optional.child),
        .@"enum" => return U == V,
        .@"union" => return typeinfo_u.@"union".layout == typeinfo_v.@"union".layout and
            @sizeOf(U) == @sizeOf(V) and
            @alignOf(U) == @alignOf(V),
        .@"fn" => {
            const fninfo_u = typeinfo_u.@"fn";
            const fninfo_v = typeinfo_v.@"fn";
            if (!std.meta.eql(fninfo_u.attrs.@"callconv", fninfo_v.attrs.@"callconv")) return false;
            if (fninfo_u.attrs.varargs != fninfo_v.attrs.varargs) return false;
            if (!fninfo_u.attrs.varargs and fninfo_u.param_types.len != fninfo_v.param_types.len) return false;

            const params_len = @min(fninfo_u.param_types.len, fninfo_v.param_types.len);
            inline for (0..params_len) |idx| {
                const param_u = fninfo_u.param_types[idx] orelse return false;
                const param_v = fninfo_v.param_types[idx] orelse return false;
                if (!isAbiCompatible(param_u, param_v)) return false;
            }

            const return_type_u = fninfo_u.return_type orelse return false;
            const return_type_v = fninfo_v.return_type orelse return false;
            if (isAbiCompatible(return_type_u, return_type_v)) return true;

            var return_info_u = @typeInfo(return_type_u);
            var return_info_v = @typeInfo(return_type_v);
            if (return_info_u == .optional and @typeInfo(return_info_u.optional.child) == .pointer) return_info_u = @typeInfo(return_info_u.optional.child);
            if (return_info_v == .optional and @typeInfo(return_info_v.optional.child) == .pointer) return_info_v = @typeInfo(return_info_v.optional.child);
            if (return_info_u != .pointer or return_info_v != .pointer) return false;

            const object_u = return_info_u.pointer.child;
            const object_v = return_info_v.pointer.child;
            if (@typeInfo(object_u) != .@"struct" or @typeInfo(object_v) != .@"struct") return false;
            return isA(object_v)(object_u) or isA(object_u)(object_v);
        },
        else => return false,
    }
}

// ABI check end
// --------------

// --------------
// subclass begin

/// Creates a new instance of an `Object` subtype.
pub fn newObject(comptime T: type) *T {
    const cFn = @extern(*const fn (Type, ?[*:0]const u8, ...) callconv(.c) *GObject.Object, .{ .name = "g_object_new" });
    return unsafeCast(T, cFn(.from(T), null));
}

/// Type-specific data
const TypeTag = struct {
    type_id: Type = .invalid,
    private_offset: c_int = 0,
};

/// Storage for the type-specific data
pub fn typeTag(comptime Object: type) *TypeTag {
    const Static = struct {
        comptime {
            _ = Object;
        }

        var tag = TypeTag{};
    };
    return &Static.tag;
}

/// Initializes all fields of the struct with their default value.
fn initStruct(comptime T: type, value: *T) void {
    const info = @typeInfo(T).@"struct";
    inline for (info.field_names, info.field_types, info.field_attrs) |field_name, Field, attrs| {
        if (attrs.defaultValue(Field)) |default_value| {
            @field(value, field_name) = default_value;
        }
    }
}

/// Registers a new static type
pub fn registerType(comptime Object: type, name: [*:0]const u8, flags: GObject.TypeFlags) Type {
    if (@hasDecl(Object, "Override")) {
        checkOverride(Object, Object.Override);
    }
    const Class: type = Object.Class;
    const class_init = struct {
        fn trampoline(class: *Class) callconv(.c) void {
            if (typeTag(Object).private_offset != 0) {
                _ = GObject.TypeClass.adjustPrivateOffset(class, &typeTag(Object).private_offset);
            }
            initStruct(Class, class);
            if (comptime @hasDecl(Object, "Override")) {
                overrideClass(Object, Object.Override, class);
            }
            if (comptime @hasDecl(Class, "init")) {
                class.init();
            }
        }
    }.trampoline;
    const instance_init = struct {
        fn trampoline(self: *Object) callconv(.c) void {
            if (comptime @hasDecl(Object, "Private")) {
                self.private = @ptrFromInt(@as(usize, @bitCast(@as(isize, @bitCast(@intFromPtr(self))) + typeTag(Object).private_offset)));
                initStruct(Object.Private, self.private);
            }
            initStruct(Object, self);
            if (comptime @hasDecl(Object, "init")) {
                self.init();
            }
        }
    }.trampoline;
    if (GLib.Once.initEnter(&typeTag(Object).type_id)) {
        var info: GObject.TypeInfo = .{
            .class_size = @sizeOf(Class),
            .base_init = null,
            .base_finalize = null,
            .class_init = @ptrCast(&class_init),
            .class_finalize = null,
            .class_data = null,
            .instance_size = @sizeOf(Object),
            .n_preallocs = 0,
            .instance_init = @ptrCast(&instance_init),
            .value_table = null,
        };
        const type_id = GObject.typeRegisterStatic(.from(Object.Parent), name, &info, flags);
        if (@hasDecl(Object, "Private")) {
            typeTag(Object).private_offset = GObject.typeAddInstancePrivate(type_id, @sizeOf(Object.Private));
        }
        if (@hasDecl(Object, "Override") and @hasDecl(Object, "Interfaces")) {
            inline for (Object.Interfaces) |Interface| {
                overrideInterface(Interface, Object.Override, type_id);
            }
        }
        GLib.Once.initLeave(&typeTag(Object).type_id, @backingInt(type_id));
    }
    return typeTag(Object).type_id;
}

fn overrideClass(comptime Object: type, comptime Override: type, class: *Object.Class) void {
    const Class = Object.Class;
    inline for (comptime std.meta.declarations(Override)) |decl| {
        if (@hasField(Class, decl)) {
            @field(class, decl) = @field(Override, decl);
        }
    }
    if (@hasDecl(Object, "Parent")) {
        overrideClass(Object.Parent, Override, @ptrCast(class));
    }
}

fn overrideInterface(comptime Interface: type, comptime Override: type, type_id: Type) void {
    const Class = Interface.Class;
    const interface_init = struct {
        pub fn trampoline(interface: *Class) callconv(.c) void {
            inline for (comptime std.meta.declarations(Override)) |decl| {
                if (@hasField(Class, decl)) {
                    @field(interface, decl) = @field(Override, decl);
                }
            }
        }
    }.trampoline;
    var info: GObject.InterfaceInfo = .{
        .interface_init = @ptrCast(&interface_init),
        .interface_finalize = null,
        .interface_data = null,
    };
    GObject.typeAddInterfaceStatic(type_id, .from(Interface), &info);
}

fn checkOverride(comptime Object: type, comptime Override: type) void {
    comptime {
        const decls = std.meta.declarations(Override);
        var overriden_count: [decls.len]usize = @splat(0);
        if (@hasDecl(Object, "Interfaces")) {
            for (Object.Interfaces) |Interface| {
                const Class = Interface.Class;
                for (decls, 0..) |decl, idx| {
                    if (@hasField(Class, decl)) {
                        overriden_count[idx] += 1;
                    }
                }
            }
        }
        var T: type = Object;
        while (true) {
            if (@hasDecl(T, "Class")) {
                const Class: type = T.Class;
                for (decls, 0..) |decl, idx| {
                    if (@hasField(Class, decl)) {
                        overriden_count[idx] += 1;
                    }
                }
                if (T != GObject.InitiallyUnowned and @hasDecl(T, "Parent")) {
                    T = T.Parent;
                } else {
                    break;
                }
            }
        }
        for (overriden_count, 0..) |count, idx| {
            if (count == 0) {
                @compileError("'" ++ decls[idx].name ++ "' does not override any method");
            }
            if (count > 1) {
                @compileError("'" ++ decls[idx].name ++ "' overrides multiple methods");
            }
        }
    }
}

/// Registers a new static type
pub fn registerInterface(comptime Interface: type, name: [*:0]const u8) Type {
    const Class: type = Interface.Class;
    const class_init = struct {
        pub fn trampoline(class: *Class) callconv(.c) void {
            initStruct(Class, class);
            if (comptime @hasDecl(Interface, "init")) {
                class.init();
            }
        }
    }.trampoline;
    if (GLib.Once.initEnter(&typeTag(Interface).type_id)) {
        var info: GObject.TypeInfo = .{
            .class_size = @sizeOf(Class),
            .base_init = null,
            .base_finalize = null,
            .class_init = @ptrCast(&class_init),
            .class_finalize = null,
            .class_data = null,
            .instance_size = 0,
            .n_preallocs = 0,
            .instance_init = null,
            .value_table = null,
        };
        const type_id = GObject.typeRegisterStatic(.interface, name, &info, .{});
        if (comptime @hasDecl(Interface, "Prerequisites")) {
            inline for (Interface.Prerequisites) |Prerequisite| {
                GObject.TypeInterface.addPrerequisite(type_id, .from(Prerequisite));
            }
        }
        GLib.Once.initLeave(&typeTag(Interface).type_id, @backingInt(type_id));
    }
    return typeTag(Interface).type_id;
}

// subclass end
// ------------
