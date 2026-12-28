/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* Opening things, always through the portals. */
namespace Lookout.Actions {
    public void open (string uri) {
        new Gtk.UriLauncher (uri).launch.begin (null, null, (object, result) => {
            try {
                ((Gtk.UriLauncher) object).launch.end (result);
            } catch (Error e) {
                warning ("Could not open: %s", e.message);
            }
        });
    }

    public void open_folder (string path) {
        new Gtk.FileLauncher (File.new_for_path (path)).launch.begin (null, null, (object, result) => {
            try {
                ((Gtk.FileLauncher) object).launch.end (result);
            } catch (Error e) {
                warning ("Could not open the folder: %s", e.message);
            }
        });
    }

    /* Starts one of the app's own commands */
    public void run (string[] argv) {
        try {
            new Subprocess.newv (argv, NONE);
        } catch (Error e) {
            warning ("Could not start %s: %s", argv[0], e.message);
        }
    }
}
