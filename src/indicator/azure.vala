/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* The function the panel looks for in a module */
public Wingpanel.Indicator? get_indicator (Module module, Wingpanel.ServerType server_type) {
    Lookout.Modules.prepare ();
    var session = new Soup.Session ();
    var tool = Lookout.Modules.az_tool (session);
    return new Lookout.Indicator (new Lookout.AzureWatcher (
        tool, Lookout.Modules.azure_login (tool), session,
        new Lookout.Store (Lookout.Paths.following ()),
        new Lookout.Store (Lookout.Paths.state (Lookout.Service.AZURE))
    ));
}
