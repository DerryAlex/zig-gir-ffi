const std = @import("std");
const generated = @import("generated/gi.zig");

test {
    @setEvalBranchQuota(10_000_000);
    _ = &generated.Gtk;
    _ = &generated.Gdk;
    _ = &generated.GdkPixbuf;
    _ = &generated.GModule;
    _ = &generated.GLib;
    _ = &generated.Gio;
    _ = &generated.GObject;
    _ = &generated.Pango;
    _ = &generated.HarfBuzz;
    _ = &generated.freetype2;
    _ = &generated.cairo;
    _ = &generated.PangoCairo;
    _ = &generated.Gsk;
    _ = &generated.Graphene;
}
