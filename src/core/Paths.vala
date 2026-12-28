/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* Which indicators are in the panel unless the person says otherwise. Azure DevOps is not, as turning it on
 * downloads the whole Azure CLI. */
namespace Lookout.Panel {
    public string default_for (Service service) {
        return service == GITHUB ? "yes" : "no";
    }
}

/* Where the app keeps things, and where a folder chosen through the portal really is. */
namespace Lookout.Paths {
    public const string ID = "io.github.jhaygood86.lookout";

    public string following () {
        return Path.build_filename (Environment.get_user_config_dir (), "lookout", "following.json");
    }

    public string state (Service service) {
        return Path.build_filename (Environment.get_user_data_dir (), "lookout", "state-%s.json".printf (service.to_key ()));
    }

    public string reviews () {
        return Path.build_filename (Environment.get_user_data_dir (), "lookout", "reviews.json");
    }

    public string tools () {
        return Path.build_filename (Environment.get_user_data_dir (), "lookout", "tools");
    }

    public string sign_ins () {
        return Path.build_filename (Environment.get_user_data_dir (), "lookout", "azure");
    }

    public string bus_name (Service service) {
        return "%s.Indicator.%s".printf (ID, service.to_key ());
    }

    /* Splits a path under the document portal into its document and what follows the shared folder's name */
    public bool document (string path, out string id, out string rest) {
        id = "";
        rest = "";
        MatchInfo match;
        if (!/^\/run\/(?:user\/[0-9]+|flatpak)\/doc\/([^\/]+)\/[^\/]+(\/.*)?$/.match (path, 0, out match)) {
            return false;
        }
        id = match.fetch (1);
        rest = match.fetch (2) ?? "";
        return true;
    }

    /* The path the person knows; @path itself when it is not one of the portal's */
    public async string real (DBusConnection bus, string path, Cancellable? cancellable = null) throws Error {
        string id, rest;
        if (!document (path, out id, out rest)) {
            return path;
        }
        var reply = yield bus.call (
            "org.freedesktop.portal.Documents", "/org/freedesktop/portal/documents",
            "org.freedesktop.portal.Documents", "GetHostPaths",
            new Variant.tuple ({ new Variant.strv ({ id }) }), new VariantType ("(a{say})"),
            NONE, -1, cancellable
        );
        var hosts = reply.get_child_value (0);
        for (var i = 0; i < hosts.n_children (); i++) {
            var entry = hosts.get_child_value (i);
            if (entry.get_child_value (0).get_string () == id) {
                return entry.get_child_value (1).get_bytestring () + rest;
            }
        }
        throw new IOError.NOT_FOUND (_("The folder is no longer shared with Lookout"));
    }
}
