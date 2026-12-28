/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* One pane from top to bottom, header included. The class names are the ones the system's stylesheets know: a
 * see-through theme makes the pane glass, and any other paints it solid. */
namespace Lookout.FlatWindow {
    public void fill (Gtk.Window window, Gtk.Stack stack) {
        stack.vexpand = true;
        cover (window, stack, new Gtk.StackSwitcher () { stack = stack });
    }

    /* The same for a window of one thing, under its own title */
    public void cover (Gtk.Window window, Gtk.Widget content, Gtk.Widget? title = null) {
        var header = new Gtk.HeaderBar ();
        if (title != null) {
            header.title_widget = title;
        }
        header.add_css_class (Granite.STYLE_CLASS_FLAT);

        var pane = new Gtk.Box (VERTICAL, 0);
        pane.add_css_class ("background");
        pane.add_css_class ("glass-pane");
        pane.append (header);
        pane.append (content);

        window.add_css_class ("glass");
        // An empty one, so that GTK does not add its own above the pane
        window.titlebar = new Gtk.Grid () { visible = false };
        window.child = pane;
    }
}
