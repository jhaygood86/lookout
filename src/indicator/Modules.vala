/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* What both modules set up. */
namespace Lookout.Modules {
    public void prepare () {
        Intl.bindtextdomain (Paths.ID, "/app/share/locale");
        Gtk.IconTheme.get_for_display (Gdk.Display.get_default ()).add_search_path ("/app/share/icons");
    }

    public AzTool az_tool (Soup.Session session) {
        return new AzTool (Paths.tools (), session);
    }

    public AzureLogin azure_login (AzTool tool) {
        return new AzureLogin (
            Path.build_filename (Environment.get_home_dir (), ".azure"), Paths.sign_ins (), tool.interpreter,
            "/app/libexec/lookout/token-helper.py"
        ) { az = tool.program };
    }
}
