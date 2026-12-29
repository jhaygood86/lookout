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
    private Reviews reviews;
    private Reviewer? reviewer = null;
    private AgentTasks.Agent[] agents = {};
    private ReviewList review_list;
    private Soup.Session session;
    private GhTool gh;
    private AzureDevOps azure;
    private bool holding = false;
    private bool resumed = false;
    private Xdp.Portal portal = new Xdp.Portal ();

    public Application () {
        Object (application_id: Paths.ID, flags: ApplicationFlags.HANDLES_COMMAND_LINE);
    }

    construct {
        add_main_option ("background", 0, NONE, NONE, _("Only put the indicators in the panel"), null);
        add_main_option ("following", 0, NONE, STRING, _("Show what is followed in one service"), "github|azure");
        add_main_option ("review", 0, NONE, STRING, _("Review a pull request with an agent"), "URL");
        add_main_option ("reviews", 0, NONE, STRING, _("Show a review"), "ID");
        add_main_option ("stop-review", 0, NONE, STRING, _("Stop a review"), "ID");
        add_main_option ("rereview", 0, NONE, STRING, _("Review a pull request again"), "ID");
        add_main_option ("updated", 0, NONE, STRING, _("A reviewed pull request has new commits"), "ID:COMMIT");
        add_main_option ("ended", 0, NONE, STRING, _("A reviewed pull request was merged or closed"), "ID");
    }

    protected override void startup () {
        base.startup ();
        Granite.init ();
        following = new Store (Paths.following ());
        reviews = new Reviews (Paths.reviews ());

        session = new Soup.Session ();
        gh = new GhTool (Paths.tools (), session);
        var az = new AzTool (Paths.tools (), session);
        var login = new AzureLogin (
            Path.build_filename (Environment.get_home_dir (), ".azure"), Paths.sign_ins (), az.interpreter,
            "/app/libexec/lookout/token-helper.py"
        ) { az = az.program };
        azure = new AzureDevOps (login, session, following, new Store (Paths.state (AZURE)));
        this.az = az;
        this.login = login;

        var show = new SimpleAction ("show-review", VariantType.STRING);
        show.activate.connect ((target) => open_review.begin (target.get_string ()));
        add_action (show);
        var again = new SimpleAction ("rereview", VariantType.STRING);
        again.activate.connect ((target) => rereview.begin (target.get_string ()));
        add_action (again);
        reviews.changed.connect (() => {
            if (review_list != null) {
                review_list.show_reviews (reviews.all);
            }
            keep_running ();
        });
    }

    private AzTool az;
    private AzureLogin login;

    /* Stays while a review is under way, with or without a window */
    private void keep_running () {
        var busy = reviewer != null && reviewer.busy ();
        if (busy && !holding) {
            hold ();
        } else if (!busy && holding) {
            release ();
        }
        holding = busy;
    }

    /* The reviewer, if this system can review in the background */
    private async Reviewer? reviewing () {
        if (reviewer != null) {
            return reviewer;
        }
        try {
            var tasks = new AgentTasks (yield Bus.get (BusType.SESSION));
            if (!(yield tasks.available ())) {
                return null;
            }
            agents = yield tasks.agents ();
            // Two calls may have got this far together
            if (reviewer != null) {
                return reviewer;
            }
            // The app's own /var/tmp is on disk, with no limit of its own
            var made = new Reviewer (reviews, tasks, GIT, "/var/tmp");
            made.set_host (GITHUB, new GitHub (gh.program, following, new Store (Paths.state (GITHUB))));
            made.set_host (AZURE, azure);
            made.finished.connect (notify_finished);
            reviewer = made;
            if (!resumed) {
                resumed = true;
                yield made.resume ();
            }
        } catch (Error e) {
            warning ("Reviews are not available: %s", e.message);
        }
        return reviewer;
    }

    private void notify_finished (Review review) {
        var what = "%s #%lld · %s".printf (review.repo, review.number, review.title);
        var title = _("The review did not finish");
        if (review.state == READY) {
            title = review.verdict == Verdict.NONE
                ? _("The review is ready") : _("Review ready: %s").printf (review.verdict.title ());
        }
        notify_about (review, title, review.state == READY ? what : "%s · %s".printf (what, review.message), "show-review");
        keep_running ();
    }

    /* Stays on screen until answered, and takes the place of what was said of this pull request before. The app may
     * have nothing else to do, so it is held until the portal has the notification. */
    private void notify_about (Review review, string title, string body, string action) {
        var notification = new VariantBuilder (VariantType.VARDICT);
        notification.add ("{sv}", "title", new Variant.string (title));
        notification.add ("{sv}", "body", new Variant.string (body));
        notification.add ("{sv}", "priority", new Variant.string ("urgent"));
        notification.add ("{sv}", "default-action", new Variant.string ("app." + action));
        notification.add ("{sv}", "default-action-target", new Variant.string (review.id));
        hold ();
        portal.add_notification.begin (
            notice_id (review.url, review.id), notification.end (), NONE, null, (object, result) => {
                try {
                    portal.add_notification.end (result);
                } catch (Error e) {
                    warning ("Could not notify: %s", e.message);
                }
                release ();
            }
        );
    }

    /* The panel found new commits on a pull request reviewed before */
    private void noticed (string what) {
        var parts = what.split (":");
        var review = parts.length == 2 ? reviews.find (parts[0]) : null;
        if (review == null || !review.watched () || review.latest_head == parts[1]) {
            return;
        }
        review.latest_head = parts[1];
        reviews.save ();
        if (review.updated ()) {
            notify_about (review, _("Updated since your review"),
                          "%s #%lld · %s".printf (review.repo, review.number, review.title), "rereview");
        }
    }

    private void ended (string id) {
        var review = reviews.find (id);
        if (review != null && review.watched ()) {
            review.ended = true;
            reviews.save ();
        }
    }

    private async void rereview (string id) {
        hold ();
        var active = yield reviewing ();
        var before = reviews.find (id);
        if (active == null || before == null || !before.watched () || followed_up (reviews.all, before)) {
            show_window ("reviews");
        } else {
            show_send_sheet (active, before.service, before.repo, before.number, before.url, before);
        }
        release ();
    }

    private void show_message (string title, string text) {
        var dialog = new Granite.MessageDialog.with_image_from_icon_name (title, text, "dialog-warning", Gtk.ButtonsType.CLOSE);
        dialog.response.connect (() => dialog.destroy ());
        add_window (dialog);
        dialog.present ();
    }

    private async void send_review (string url) {
        hold ();
        var at = url.last_index_of (url.contains ("/pullrequest/") ? "/pullrequest/" : "/pull/");
        Service service = GITHUB;
        var repo = "";
        var number = pull_number (url);
        var active = yield reviewing ();
        if (active == null) {
            show_message (_("Reviews need a newer Oculus Desktop"), _("Update the system, then try again."));
        } else if (number == 0 || at < 0 || !Checkouts.parse_remote (url.substring (0, at), out service, out repo)) {
            show_message (_("That is not a pull request Lookout can review"), url);
        } else {
            show_send_sheet (active, service, repo, number, url);
        }
        release ();
    }

    private void show_send_sheet (Reviewer active, Service service, string repo, int64 number, string url,
                                  Review? before = null) {
        string above, inherited_agent, inherited_model, everything, preferred, preferred_model;
        following.reload ();
        Instructions.inherited (following, service, repo, out above, out inherited_agent, out inherited_model);
        Instructions.effective (following, service, repo, out everything, out preferred, out preferred_model);
        // Reviewing again starts from who did it last time
        if (before != null && before.agent != "") {
            preferred = before.agent;
            preferred_model = before.model;
        }
        var window = new Gtk.Window () { title = "Lookout", default_width = 460 };
        var what = before == null ? _("Review %s #%lld with AI") : _("Re-Review %s #%lld");
        var sheet = new SendSheet (what.printf (repo, number), repo, agents, preferred, above,
                                   following.instructions (service, repo), before != null, preferred_model);
        ModelLoader.connect_to (sheet.models, active.tasks);
        sheet.ask_models ();
        sheet.cancelled.connect (() => window.destroy ());
        sheet.start_requested.connect ((agent, level, save, fresh) => {
            if (save) {
                following.reload ();
                following.set_instructions (service, repo, level);
            }
            window.destroy ();
            start_review.begin (active, new Review () {
                service = service, repo = repo, number = number, url = url, title = url,
                agent = agent, model = sheet.models.model, instructions = Instructions.combine (above, level.text, level.replace),
                previous = before != null ? before.id : "", fresh = fresh
            });
        });
        FlatWindow.cover (window, sheet);
        add_window (window);
        window.present ();
    }

    private async void start_review (Reviewer active, Review review) {
        hold ();
        try {
            if (review.service == GITHUB) {
                yield gh.ensure ();
            } else {
                yield az.ensure ();
            }
            var checkout = following.checkout (review.service, review.repo);
            var folder = checkout != null
                && Checkouts.remote_for (checkout.access_path, review.service, review.repo) != null
                ? checkout.access_path : null;
            active.start.begin (review, folder);
        } catch (Error e) {
            show_message (_("The review could not be started"), e.message);
        }
        release ();
    }

    private async void stop_review (string id) {
        hold ();
        var active = yield reviewing ();
        var review = reviews.find (id);
        if (active != null && review != null) {
            yield active.cancel (review);
        }
        release ();
    }

    private async void open_review (string id) {
        hold ();
        var active = yield reviewing ();
        var review = reviews.find (id);
        if (active == null || review == null || (review.state != READY && review.state != POSTED)) {
            show_window ("reviews");
        } else {
            show_editor (active, review);
        }
        release ();
    }

    private void show_editor (Reviewer active, Review review) {
        var window = new Gtk.Window () { title = _("Review"), default_width = 640, default_height = 720 };
        var editor = new ReviewEditor (review, active.diff (review));
        uint saving = 0;
        editor.edited.connect (() => {
            if (saving == 0) {
                saving = Timeout.add (500, () => {
                    saving = 0;
                    reviews.save ();
                    return Source.REMOVE;
                });
            }
        });
        editor.post_requested.connect ((choice) => {
            var anyway = editor.moved;
            editor.show_busy (_("Posting…"));
            active.post.begin (review, choice, anyway, (object, result) => {
                try {
                    active.post.end (result);
                    editor.show_posted ("");
                } catch (ReviewError.MOVED e) {
                    editor.show_moved (e.message);
                } catch (ReviewError.UNRESOLVED e) {
                    editor.show_posted (e.message);
                } catch (Error e) {
                    editor.show_failed (_("Not everything was posted: %s").printf (e.message));
                }
            });
        });
        editor.resolve_requested.connect (() => {
            editor.show_busy (_("Resolving…"));
            active.resolve.begin (review, (object, result) => {
                try {
                    active.resolve.end (result);
                    editor.show_posted ("");
                } catch (Error e) {
                    editor.show_posted (e.message);
                }
            });
        });
        editor.browse_requested.connect (() => Actions.open (review.page ()));
        editor.close_requested.connect (() => window.destroy ());
        editor.discard_requested.connect (() => {
            active.discard (review);
            window.destroy ();
        });
        window.close_request.connect (() => {
            reviews.save ();
            return false;
        });
        FlatWindow.cover (window, editor);
        add_window (window);
        window.present ();
    }

    /* Opened over D-Bus, as the applications menu does for an activatable app */
    protected override void activate () {
        show_window (null);
    }

    protected override int command_line (ApplicationCommandLine line) {
        var options = line.get_options_dict ();
        foreach (var service in new Service[] { GITHUB, AZURE }) {
            start_indicator.begin (service);
        }
        var review = options.lookup_value ("review", VariantType.STRING);
        var shown = options.lookup_value ("reviews", VariantType.STRING);
        var stopped = options.lookup_value ("stop-review", VariantType.STRING);
        var again = options.lookup_value ("rereview", VariantType.STRING);
        var moved = options.lookup_value ("updated", VariantType.STRING);
        var over = options.lookup_value ("ended", VariantType.STRING);
        if (moved != null) {
            noticed (moved.get_string ());
        } else if (over != null) {
            ended (over.get_string ());
        } else if (again != null) {
            rereview.begin (again.get_string ());
        } else if (review != null) {
            send_review.begin (review.get_string ());
        } else if (shown != null) {
            open_review.begin (shown.get_string ());
        } else if (stopped != null) {
            stop_review.begin (stopped.get_string ());
        } else if (!options.contains ("background")) {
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

    private void show_window (string? page) {
        if (window == null) {
            build_window ();
        }
        if (page == "azure" || page == "github" || page == "reviews") {
            stack.visible_child_name = page;
        }
        window.present ();
        var service = stack.visible_child as ServicePage;
        if (service != null) {
            service.show_first ();
        }
    }

    private void build_window () {
        Gtk.IconTheme.get_for_display (Gdk.Display.get_default ()).add_search_path ("/app/share/icons");

        pages = {
            new GitHubPage (following, gh, new Store (Paths.state (GITHUB))) { git = GIT },
            new AzurePage (following, az, login, azure) { git = GIT }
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
        review_list = new ReviewList ();
        review_list.show_reviews (reviews.all);
        review_list.open_requested.connect ((review) => open_review.begin (review.id));
        review_list.browse_requested.connect ((review) => Actions.open (review.page ()));
        review_list.rereview_requested.connect ((review) => rereview.begin (review.id));
        review_list.stop_requested.connect ((review) => stop_review.begin (review.id));
        review_list.discard_requested.connect ((review) => {
            if (reviewer != null) {
                reviewer.discard (review);
            }
        });
        stack.notify["visible-child"].connect (() => {
            var service = stack.visible_child as ServicePage;
            if (service != null) {
                service.show_first ();
            }
        });

        window = new Gtk.ApplicationWindow (this) {
            title = "Lookout",
            default_width = 560,
            default_height = 680
        };
        FlatWindow.fill (window, stack);
        window.close_request.connect (() => {
            window = null;
            review_list = null;
            return false;
        });

        add_reviews.begin ();
        start_at_sign_in.begin ();
    }

    /* The Reviews tab and the settings that go with it, where the system can review */
    private async void add_reviews () {
        if ((yield reviewing ()) == null || window == null) {
            return;
        }
        stack.add_titled (review_list, "reviews", _("Reviews"));
        foreach (var page in pages) {
            page.set_agents (agents, reviewer.tasks);
        }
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
