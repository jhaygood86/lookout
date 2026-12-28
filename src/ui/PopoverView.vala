/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* The popover of one indicator. It only draws a Snapshot; what the buttons do is the caller's to decide. */
public class Lookout.PopoverView : Gtk.Box {
    private const int ROWS_SHOWN = 5;
    private const int ROWS_MOST = 25;

    public signal void open_requested (Item item);
    public signal void dismiss_requested (Item item);
    public signal void mark_read_requested (Item item);
    public signal void mark_all_read_requested ();
    public signal void ask_requested (Item item);
    public signal void refresh_requested ();
    public signal void following_requested ();
    public signal void review_requested (Item item);
    public signal void review_opened (Review review);
    public signal void review_stopped (Review review);

    /* Whether an item's repository has a checkout, which is when Ask Agent is offered */
    public delegate bool HasCheckout (string repo);

    public Service service { get; construct; }
    private HasCheckout has_checkout;
    private Gtk.Box body;
    private bool[] expanded = new bool[Section.REPOSITORIES + 1];
    private Snapshot? shown = null;
    private GenericArray<Review> reviews = new GenericArray<Review> ();
    /* Whether this system can review in the background */
    private bool can_review = false;

    public PopoverView (Service service, owned HasCheckout has_checkout) {
        Object (service: service, orientation: Gtk.Orientation.VERTICAL, spacing: 0);
        this.has_checkout = (owned) has_checkout;
    }

    construct {
        width_request = 380;

        var title = new Gtk.Label (service.title ()) {
            xalign = 0,
            hexpand = true
        };
        title.add_css_class (Granite.STYLE_CLASS_H4_LABEL);

        var refresh = new Gtk.Button.from_icon_name ("view-refresh-symbolic") {
            tooltip_text = _("Refresh")
        };
        refresh.clicked.connect (() => refresh_requested ());

        var following = new Gtk.Button.with_label (_("Following…"));
        following.add_css_class (Granite.STYLE_CLASS_FLAT);
        following.add_css_class (Granite.STYLE_CLASS_MENUITEM);
        ((Gtk.Label) following.child).xalign = 0;
        following.clicked.connect (() => following_requested ());

        var header = new Gtk.Box (HORIZONTAL, 6) {
            margin_start = 12,
            margin_end = 6,
            margin_top = 6,
            margin_bottom = 6
        };
        header.append (title);
        header.append (refresh);

        body = new Gtk.Box (VERTICAL, 0);

        var scrolled = new Gtk.ScrolledWindow () {
            child = body,
            hscrollbar_policy = NEVER,
            propagate_natural_height = true,
            max_content_height = 560
        };

        append (header);
        append (new Gtk.Separator (HORIZONTAL));
        append (scrolled);
        append (new Gtk.Separator (HORIZONTAL));
        append (following);
    }

    public void show_reviews (GenericArray<Review> all, bool available) {
        can_review = available;
        reviews = new GenericArray<Review> ();
        foreach (unowned var review in all.data) {
            if (review.service == service && review.state != ReviewState.POSTED) {
                reviews.add (review);
            }
        }
        if (shown != null) {
            show_snapshot (shown);
        }
    }

    public void show_snapshot (Snapshot snapshot) {
        shown = snapshot;

        Gtk.Widget? child;
        while ((child = body.get_first_child ()) != null) {
            body.remove (child);
        }

        if (snapshot.status != Status.READY) {
            body.append (message_row (snapshot.message, snapshot.status));
            return;
        }

        if (snapshot.message != "") {
            body.append (message_row (snapshot.message, snapshot.status));
        }

        var empty = true;
        if (reviews.length > 0) {
            add_reviews ();
            empty = false;
        }
        for (int s = Section.ATTENTION; s <= Section.REPOSITORIES; s++) {
            var section = (Section) s;
            if (snapshot.items (section).length > 0) {
                add_section (snapshot, section);
                empty = false;
            }
        }

        if (snapshot.contributions.length > 0) {
            add_contributions (snapshot);
            empty = false;
        }

        if (empty) {
            body.append (message_row (_("Nothing to show. Follow something to see it here."), Status.READY));
        }
    }

    private void add_reviews () {
        var heading = new Gtk.Box (HORIZONTAL, 6) {
            margin_start = 3,
            margin_end = 9,
            margin_top = 9
        };
        heading.append (new Granite.HeaderLabel (_("AI Reviews")) { hexpand = true });
        body.append (heading);
        for (var i = 0; i < reviews.length && i < ROWS_SHOWN; i++) {
            var review = reviews[i];
            var words = new Gtk.Box (VERTICAL, 0) { hexpand = true };
            words.append (new Gtk.Label (review.title != "" ? review.title : review.repo) {
                xalign = 0, ellipsize = END, max_width_chars = 34
            });
            var subtitle = new Gtk.Label (
                "%s #%lld · %s".printf (review.repo, review.number, ReviewViews.state_text (review))
            ) { xalign = 0, ellipsize = END, max_width_chars = 40 };
            subtitle.add_css_class (Granite.CssClass.DIM);
            subtitle.add_css_class (Granite.CssClass.SMALL);
            words.append (subtitle);
            var content = new Gtk.Box (HORIZONTAL, 9);
            content.append (new Gtk.Image.from_icon_name (ReviewViews.state_icon (review.state)) { valign = CENTER });
            content.append (words);
            var open = new Gtk.Button () { child = content, hexpand = true };
            open.add_css_class (Granite.STYLE_CLASS_FLAT);
            open.add_css_class (Granite.STYLE_CLASS_MENUITEM);
            open.clicked.connect (() => review_opened (review));
            var box = new Gtk.Box (HORIZONTAL, 0) { margin_start = 3, margin_end = 6 };
            box.append (open);
            if (review.state.working ()) {
                box.append (action ("process-stop-symbolic", _("Stop"), () => review_stopped (review)));
            }
            body.append (box);
        }
    }

    private Gtk.Widget message_row (string message, Status status) {
        var box = new Gtk.Box (HORIZONTAL, 9) {
            margin_start = 12,
            margin_end = 12,
            margin_top = 12,
            margin_bottom = 12
        };

        if (status == LOADING || status == DOWNLOADING) {
            box.append (new Gtk.Spinner () { spinning = true });
        } else if (status != READY) {
            box.append (new Gtk.Image.from_icon_name ("dialog-warning-symbolic"));
        }

        box.append (new Gtk.Label (message) {
            wrap = true,
            xalign = 0,
            max_width_chars = 40,
            hexpand = true
        });
        return box;
    }

    private void add_section (Snapshot snapshot, Section section) {
        unowned var items = snapshot.items (section);

        var heading = new Gtk.Box (HORIZONTAL, 6) {
            margin_start = 3,
            margin_end = 9,
            margin_top = 9
        };
        var label = new Granite.HeaderLabel (section.title (service)) {
            hexpand = true
        };
        heading.append (label);

        if (section == ATTENTION) {
            var count = new Gtk.Label (items.length.to_string ());
            count.add_css_class (Granite.CssClass.DIM);
            heading.append (count);
        } else if (section == NOTIFICATIONS) {
            var all = new Gtk.Button.with_label (_("Mark All Read"));
            all.add_css_class (Granite.STYLE_CLASS_FLAT);
            all.clicked.connect (() => mark_all_read_requested ());
            heading.append (all);
        }

        body.append (heading);

        var most = expanded[section] ? ROWS_MOST : ROWS_SHOWN;
        for (var i = 0; i < items.length && i < most; i++) {
            body.append (row (items[i], section == ATTENTION || section == PULLS));
        }

        if (items.length > ROWS_SHOWN) {
            var more = new Gtk.Button.with_label (
                expanded[section] ? _("Show Fewer") : _("Show %d More").printf (int.min (items.length, ROWS_MOST) - ROWS_SHOWN)
            ) {
                halign = START,
                margin_start = 6
            };
            more.add_css_class (Granite.STYLE_CLASS_FLAT);
            more.add_css_class (Granite.STYLE_CLASS_MENUITEM);
            var index = (int) section;
            more.clicked.connect (() => {
                expanded[index] = !expanded[index];
                show_snapshot (shown);
            });
            body.append (more);
        }
    }

    private Gtk.Widget row (Item item, bool reviewable) {
        var icon = new Gtk.Image.from_icon_name (item.state.icon_name ()) {
            valign = CENTER
        };
        if (item.state == FAILURE) {
            icon.add_css_class (Granite.CssClass.ERROR);
        } else if (item.state == SUCCESS) {
            icon.add_css_class (Granite.CssClass.SUCCESS);
        } else if (item.state == PENDING || item.state == REVIEW) {
            icon.add_css_class (Granite.CssClass.WARNING);
        } else if (item.state == UNREAD) {
            icon.add_css_class (Granite.CssClass.ACCENT);
        }

        var title = new Gtk.Label (item.title) {
            xalign = 0,
            ellipsize = END,
            max_width_chars = 34
        };
        var subtitle = new Gtk.Label (item.subtitle) {
            xalign = 0,
            ellipsize = END,
            max_width_chars = 40
        };
        subtitle.add_css_class (Granite.CssClass.DIM);
        subtitle.add_css_class (Granite.CssClass.SMALL);

        var words = new Gtk.Box (VERTICAL, 0) {
            hexpand = true
        };
        words.append (title);
        words.append (subtitle);

        var content = new Gtk.Box (HORIZONTAL, 9);
        content.append (icon);
        content.append (words);

        var open = new Gtk.Button () {
            child = content,
            hexpand = true,
            tooltip_text = item.title
        };
        open.add_css_class (Granite.STYLE_CLASS_FLAT);
        open.add_css_class (Granite.STYLE_CLASS_MENUITEM);
        open.clicked.connect (() => open_requested (item));

        var box = new Gtk.Box (HORIZONTAL, 0) {
            margin_start = 3,
            margin_end = 6
        };
        box.append (open);

        if (item.repo != "" && has_checkout (item.repo)) {
            box.append (action ("ai-ask-symbolic", _("Ask Agent"), () => ask_requested (item)));
        }
        if (reviewable && can_review && pull_number (item.url) > 0) {
            box.append (action ("edit-find-symbolic", _("Review with AI"), () => review_requested (item)));
        }
        if (item.markable) {
            box.append (action ("object-select-symbolic", _("Mark as read"), () => mark_read_requested (item)));
        }
        if (item.dismissable) {
            box.append (action ("window-close-symbolic", _("Dismiss"), () => dismiss_requested (item)));
        }

        return box;
    }

    private delegate void Pressed ();

    private Gtk.Button action (string icon, string tooltip, owned Pressed pressed) {
        var button = new Gtk.Button.from_icon_name (icon) {
            tooltip_text = tooltip,
            valign = CENTER
        };
        button.add_css_class (Granite.STYLE_CLASS_FLAT);
        button.clicked.connect (() => pressed ());
        return button;
    }

    private void add_contributions (Snapshot snapshot) {
        var heading = new Gtk.Box (HORIZONTAL, 6) {
            margin_start = 3,
            margin_end = 12,
            margin_top = 9
        };
        heading.append (new Granite.HeaderLabel (_("Contributions")) { hexpand = true });
        var total = new Gtk.Label (_("%d this year").printf (snapshot.contributions_total));
        total.add_css_class (Granite.CssClass.DIM);
        heading.append (total);
        body.append (heading);
        body.append (new ContributionGraph (snapshot.contributions) {
            margin_start = 12,
            margin_end = 12,
            margin_bottom = 12
        });
    }
}

/* The year as columns of weeks, shaded in the accent color */
public class Lookout.ContributionGraph : Gtk.Widget {
    private const int WEEKS = 40;
    private const float GAP = 2;

    private int[] levels;

    public ContributionGraph (int[] levels) {
        this.levels = levels;
        tooltip_text = _("Contributions, most recent on the right");
        // Its text color is then the theme's accent
        add_css_class (Granite.CssClass.ACCENT);
    }

    public override Gtk.SizeRequestMode get_request_mode () {
        return HEIGHT_FOR_WIDTH;
    }

    public override void measure (
        Gtk.Orientation orientation, int for_size, out int minimum, out int natural,
        out int minimum_baseline, out int natural_baseline
    ) {
        minimum_baseline = natural_baseline = -1;
        if (orientation == HORIZONTAL) {
            minimum = 200;
            natural = 356;
        } else {
            var width = for_size > 0 ? for_size : 356;
            var cell = (width - GAP * (WEEKS - 1)) / WEEKS;
            minimum = natural = (int) Math.ceilf (cell * 7 + GAP * 6);
        }
    }

    public override void snapshot (Gtk.Snapshot snapshot) {
        var cell = (get_width () - GAP * (WEEKS - 1)) / WEEKS;
        var accent = get_color ();

        var first = int.max (0, levels.length - WEEKS * 7);
        for (var i = first; i < levels.length; i++) {
            var column = (i - first) / 7;
            var row = (i - first) % 7;
            var fill = accent;
            if (levels[i] == 0) {
                fill.alpha = 0.12f;
            } else {
                fill.alpha = 0.25f + 0.1875f * levels[i];
            }

            var rect = Graphene.Rect ();
            rect.init (column * (cell + GAP), row * (cell + GAP), cell, cell);
            snapshot.append_color (fill, rect);
        }
    }
}
