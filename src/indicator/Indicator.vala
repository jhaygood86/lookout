/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* One service in the panel: its mark, a count of what waits and a dot while something runs. */
public class Lookout.Indicator : Wingpanel.Indicator {
    public Watcher watcher { get; construct; }

    private Gtk.Box? display = null;
    private Gtk.Label count;
    private Gtk.Box dot;
    private PopoverView? view = null;
    private Reviews reviews = new Reviews (Paths.reviews ());
    private Follower follower = new Follower ();
    private bool can_review = false;

    private Xdp.Portal portal = new Xdp.Portal ();
    /* What clicking each notification opens */
    private HashTable<string, string> links = new HashTable<string, string> (str_hash, str_equal);
    private uint owned_name = 0;

    public Indicator (Watcher watcher) {
        Object (
            code_name: "%s.%s".printf (Paths.ID, watcher.service.to_key ()),
            visible: true,
            watcher: watcher
        );
    }

    construct {
        // Tells the launcher that this one is in the panel
        owned_name = Bus.own_name (BusType.SESSION, Paths.bus_name (watcher.service), NONE);

        watcher.following.watch ();
        watcher.following.changed.connect (() => show_or_hide ());
        watcher.updated.connect ((snapshot) => {
            draw (snapshot);
            if (snapshot.status == READY && visible && can_review) {
                follower.check.begin (reviews, watcher.service, watcher.host);
            }
        });
        // The app alone writes the reviews, and tells the person
        follower.moved.connect ((review, head) => Actions.run ({ Paths.ID, "--updated=%s:%s".printf (review.id, head) }));
        follower.ended.connect ((review) => Actions.run ({ Paths.ID, "--ended=" + review.id }));
        watcher.news.connect ((item) => notify_of (item));
        portal.notification_action_invoked.connect ((id, action) => {
            var url = links[id];
            if (url != null) {
                Actions.open (url);
            }
        });

        reviews.watch ();
        reviews.changed.connect (() => {
            if (view != null) {
                view.show_reviews (reviews.all, can_review);
            }
        });
        find_reviewing.begin ();

        show_or_hide ();
        watcher.start ();
    }

    private async void find_reviewing () {
        try {
            can_review = yield new AgentTasks (yield Bus.get (BusType.SESSION)).available ();
        } catch (Error e) {
            debug ("%s", e.message);
        }
        if (view != null) {
            view.show_reviews (reviews.all, can_review);
        }
    }

    private void show_or_hide () {
        var key = "panel-" + watcher.service.to_key ();
        visible = watcher.following.setting (key, Panel.default_for (watcher.service)) == "yes";
        watcher.active = visible;
    }

    public override Gtk.Widget get_display_widget () {
        if (display == null) {
            var icon = new Gtk.Image.from_icon_name ("lookout-%s-symbolic".printf (watcher.service.to_key ()));
            count = new Gtk.Label (null) { visible = false };
            dot = new Gtk.Box (HORIZONTAL, 0) {
                width_request = 6,
                height_request = 6,
                valign = END,
                visible = false,
                tooltip_text = _("Something is running")
            };
            dot.add_css_class ("lookout-running");

            var css = new Gtk.CssProvider ();
            css.load_from_string (".lookout-running { background: currentColor; border-radius: 3px; margin-bottom: 4px; }");
            Gtk.StyleContext.add_provider_for_display (
                Gdk.Display.get_default (), css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION
            );

            display = new Gtk.Box (HORIZONTAL, 3) {
                valign = CENTER
            };
            display.append (icon);
            display.append (count);
            display.append (dot);
            draw (watcher.snapshot);
        }
        return display;
    }

    public override Gtk.Widget? get_widget () {
        if (view == null) {
            view = new PopoverView (watcher.service, (repo) => watcher.has_checkout (repo));
            view.open_requested.connect ((item) => {
                close ();
                Actions.open (item.url);
            });
            view.dismiss_requested.connect ((item) => watcher.dismiss (item));
            view.mark_read_requested.connect ((item) => mark_read.begin (item));
            view.mark_all_read_requested.connect (() => mark_read.begin (null));
            view.ask_requested.connect ((item) => ask.begin (item));
            view.refresh_requested.connect (() => watcher.refresh.begin ());
            view.following_requested.connect (() => {
                close ();
                Actions.run ({ Paths.ID, "--following=" + watcher.service.to_key () });
            });
            view.review_requested.connect ((item) => {
                close ();
                Actions.run ({ Paths.ID, "--review=" + item.url });
            });
            view.review_opened.connect ((review) => {
                close ();
                Actions.run ({ Paths.ID, "--reviews=" + review.id });
            });
            view.review_stopped.connect ((review) => Actions.run ({ Paths.ID, "--stop-review=" + review.id }));
            view.review_browsed.connect ((review) => {
                close ();
                Actions.open (review.page ());
            });
            view.rereview_requested.connect ((review) => {
                close ();
                Actions.run ({ Paths.ID, "--rereview=" + review.id });
            });
            view.show_reviews (reviews.all, can_review);
            view.show_snapshot (watcher.snapshot);
        }
        return view;
    }

    public override void opened () {
        watcher.refresh_if_old ();
    }

    public override void closed () {
    }

    private void draw (Snapshot snapshot) {
        if (display != null) {
            var waiting = snapshot.attention_count ();
            count.label = waiting > 99 ? "99+" : waiting.to_string ();
            count.visible = waiting > 0;
            dot.visible = snapshot.running ();
            display.tooltip_text = snapshot.status == READY
                ? _("%s: %u waiting").printf (snapshot.service.title (), waiting)
                : snapshot.service.title ();
        }
        if (view != null) {
            view.show_snapshot (snapshot);
        }
    }

    private async void mark_read (Item? item) {
        try {
            if (item != null) {
                yield watcher.mark_read (item);
            } else {
                yield watcher.mark_all_read ();
            }
        } catch (Error e) {
            warning ("Could not mark as read: %s", e.message);
        }
    }

    private async void ask (Item item) {
        close ();
        try {
            var checkout = watcher.following.checkout (watcher.service, item.repo);
            if (checkout == null) {
                return;
            }
            var bus = yield Bus.get (BusType.SESSION);
            var directory = yield Paths.real (bus, checkout.access_path);
            Actions.open (watcher.ask_link (item, directory, checkout.access_path));
        } catch (Error e) {
            send ("ask", _("Could not ask the agent"), e.message, null);
        }
    }

    private void notify_of (Item item) {
        if (visible) {
            send (notice_id (item.url, item.id), "%s · %s".printf (watcher.service.title (), item.title), item.subtitle, item.url);
        }
    }

    private void send (string id, string title, string body, string? url) {
        var notification = new VariantBuilder (VariantType.VARDICT);
        notification.add ("{sv}", "title", new Variant.string (title));
        notification.add ("{sv}", "body", new Variant.string (body));
        if (url != null) {
            links[id] = url;
            notification.add ("{sv}", "default-action", new Variant.string ("open"));
        }
        portal.add_notification.begin (id, notification.end (), NONE, null, (object, result) => {
            try {
                portal.add_notification.end (result);
            } catch (Error e) {
                warning ("Could not notify: %s", e.message);
            }
        });
    }
}
