/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* The app's own command: puts the indicators in the panel and shows the Following window. */
public class Lookout.Application : Gtk.Application {
    private const string PANEL = "com.oculusdesktop.wingpanel";
    private const string GIT = "/app/bin/git";

    private Gtk.Window? window = null;
    private Gtk.Stack stack;
    private ServicePage[] pages = {};
    private Store following;

    public Application () {
        Object (application_id: Paths.ID, flags: ApplicationFlags.HANDLES_COMMAND_LINE);
    }

    construct {
        add_main_option ("background", 0, NONE, NONE, _("Only put the indicators in the panel"), null);
        add_main_option ("following", 0, NONE, STRING, _("Show what is followed in one service"), "github|azure");
    }

    protected override void startup () {
        base.startup ();
        Granite.init ();
        following = new Store (Paths.following ());
    }

    protected override int command_line (ApplicationCommandLine line) {
        var options = line.get_options_dict ();
        foreach (var service in new Service[] { GITHUB, AZURE }) {
            start_indicator.begin (service);
        }
        if (!options.contains ("background")) {
            var chosen = options.lookup_value ("following", VariantType.STRING);
            show_window (chosen != null ? chosen.get_string () : null);
        }
        return 0;
    }

    /* Starts the indicator of a service that is on and not in the panel already */
    private async void start_indicator (Service service) {
        if (following.setting ("panel-" + service.to_key (), Panel.default_for (service)) != "yes") {
            return;
        }
        hold ();
        try {
            var bus = yield Bus.get (BusType.SESSION);
            var reply = yield bus.call (
                "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "NameHasOwner",
                new Variant ("(s)", Paths.bus_name (service)), new VariantType ("(b)"), NONE, -1
            );
            bool running;
            reply.get ("(b)", out running);
            if (!running) {
                Actions.run ({
                    PANEL, "--indicator=/app/lib/wingpanel-9/liblookout-%s.so".printf (service.to_key ())
                });
            }
        } catch (Error e) {
            warning ("Could not start the indicator: %s", e.message);
        }
        release ();
    }

    private void show_window (string? service) {
        if (window == null) {
            build_window ();
        }
        if (service == "azure" || service == "github") {
            stack.visible_child_name = service;
        }
        window.present ();
        ((ServicePage) stack.visible_child).show_first ();
    }

    private void build_window () {
        Gtk.IconTheme.get_for_display (Gdk.Display.get_default ()).add_search_path ("/app/share/icons");
        var session = new Soup.Session ();
        var gh = new GhTool (Paths.tools (), session);
        var az = new AzTool (Paths.tools (), session);
        var login = new AzureLogin (
            Path.build_filename (Environment.get_home_dir (), ".azure"), Paths.sign_ins (), az.interpreter,
            "/app/libexec/lookout/token-helper.py"
        ) { az = az.program };

        pages = {
            new GitHubPage (following, gh, new Store (Paths.state (GITHUB))) { git = GIT },
            new AzurePage (following, az, login,
                           new AzureDevOps (login, session, following, new Store (Paths.state (AZURE)))) { git = GIT }
        };
        stack = new Gtk.Stack ();
        foreach (var page in pages) {
            stack.add_titled (page, page.service.to_key (), page.service.title ());
            var service = page.service;
            page.panel_changed.connect ((shown) => {
                if (shown) {
                    start_indicator.begin (service);
                }
            });
        }
        stack.notify["visible-child"].connect (() => ((ServicePage) stack.visible_child).show_first ());

        window = new Gtk.ApplicationWindow (this) {
            title = "Lookout",
            default_width = 560,
            default_height = 680
        };
        FlatWindow.fill (window, stack);
        window.close_request.connect (() => {
            window = null;
            return false;
        });

        start_at_sign_in.begin ();
    }

    private async void start_at_sign_in () {
        var command = new GenericArray<weak string> ();
        command.add (Paths.ID);
        command.add ("--background");
        try {
            yield new Xdp.Portal ().request_background (
                null, _("Keep Lookout’s indicators in the panel"), command, AUTOSTART, null
            );
        } catch (Error e) {
            warning ("Cannot start at sign-in: %s", e.message);
        }
    }

    public static int main (string[] args) {
        Intl.setlocale (LocaleCategory.ALL, "");
        Intl.bindtextdomain (Paths.ID, "/app/share/locale");
        Intl.textdomain (Paths.ID);
        return new Application ().run (args);
    }
}
