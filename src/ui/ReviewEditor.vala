/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* The editor is apart from the other review screens so that the panel indicators need not load GtkSourceView. */

/* The lines of a diff around a comment, highlighted as the kind of file they are from. */
public class Lookout.CodeSnippet : Gtk.Box {
    private static GtkSource.StyleSchemeManager? schemes = null;

    /* Each line of @context begins with the diff's +, - or space */
    public CodeSnippet (string path, string context) {
        Object (orientation: Gtk.Orientation.VERTICAL);

        string[] markers = {};
        var code = new StringBuilder ();
        foreach (unowned var line in context.split ("\n")) {
            if (markers.length > 0) {
                code.append_c ('\n');
            }
            markers += line == "" ? " " : line.substring (0, line.index_of_nth_char (1));
            code.append (line == "" ? "" : line.substring (line.index_of_nth_char (1)));
        }

        var buffer = new GtkSource.Buffer (null) {
            language = GtkSource.LanguageManager.get_default ().guess_language (path, null),
            highlight_matching_brackets = false
        };
        buffer.text = code.str;

        var added = buffer.create_tag (null, "paragraph-background", "rgba(104,183,35,0.18)");
        var removed = buffer.create_tag (null, "paragraph-background", "rgba(198,38,46,0.16)");
        for (var i = 0; i < markers.length; i++) {
            if (markers[i] == "+" || markers[i] == "-") {
                Gtk.TextIter start, end;
                buffer.get_iter_at_line (out start, i);
                end = start;
                end.forward_line ();
                buffer.apply_tag (markers[i] == "+" ? added : removed, start, end);
            }
        }

        var view = new GtkSource.View.with_buffer (buffer) {
            editable = false,
            cursor_visible = false,
            monospace = true,
            top_margin = 3,
            bottom_margin = 3,
            left_margin = 3
        };
        view.add_css_class (Granite.CssClass.SMALL);
        view.update_property (Gtk.AccessibleProperty.LABEL, _("Changed lines of %s").printf (path), -1);
        view.get_gutter (Gtk.TextWindowType.LEFT).insert (new Markers (markers), 0);

        var scrolled = new Gtk.ScrolledWindow () {
            child = view,
            vscrollbar_policy = NEVER,
            propagate_natural_height = true
        };
        var frame = new Gtk.Frame (null) { child = scrolled };
        append (frame);

        if (schemes == null) {
            schemes = new GtkSource.StyleSchemeManager ();
            schemes.append_search_path ("resource:///io/github/jhaygood86/lookout/styles");
        }
        // Light text means a dark theme, whichever theme it is
        view.map.connect (() => {
            var text = get_color ();
            var dark = 0.299 * text.red + 0.587 * text.green + 0.114 * text.blue > 0.5;
            buffer.style_scheme = schemes.get_scheme (dark ? "lookout-dark" : "lookout-light");
            Gtk.TextIter start, end;
            buffer.get_bounds (out start, out end);
            buffer.ensure_highlight (start, end);
        });
    }

    /* The diff's + and - beside the code, out of the way of the highlighting */
    private class Markers : GtkSource.GutterRendererText {
        private string[] markers;

        public Markers (string[] markers) {
            Object (xpad: 4, width_request: 16);
            this.markers = markers;
        }

        public override void query_data (Object lines, uint line) {
            text = line < markers.length ? markers[line] : "";
        }
    }
}

/* The agent's review, for the person to change before any of it is posted, and what became of it once it is. */
public class Lookout.ReviewEditor : Gtk.Box {
    public signal void post_requested (Choice choice);
    public signal void resolve_requested ();
    public signal void browse_requested ();
    public signal void close_requested ();
    public signal void discard_requested ();
    /* Something was changed and is worth keeping */
    public signal void edited ();

    public Review review { get; private set; }
    /* The pull request has moved on: only a comment can be posted now */
    public bool moved { get; private set; default = false; }
    private HashTable<string, Diff.File> files;
    private Gtk.Box comments;
    private Gtk.Label status = new Gtk.Label (null) { xalign = 0, wrap = true, max_width_chars = 60 };
    /* The mark beside the status once posted */
    private Gtk.Image mark = new Gtk.Image () { visible = false };
    private Gtk.Box line = new Gtk.Box (HORIZONTAL, 6);
    private Gtk.Box actions = new Gtk.Box (HORIZONTAL, 6) { halign = END };

    public ReviewEditor (Review review, string diff) {
        Object (orientation: Gtk.Orientation.VERTICAL);
        this.review = review;
        files = Diff.parse (diff);
        status.add_css_class (Granite.CssClass.SMALL);
        line.append (mark);
        line.append (status);
        build ();
    }

    private void build () {
        Gtk.Widget? child;
        while ((child = get_first_child ()) != null) {
            remove (child);
        }
        var editable = review.state == ReviewState.READY;
        var box = ReviewViews.page ();

        box.append (new Granite.HeaderLabel (review.title) {
            secondary_text = "%s #%lld".printf (review.repo, review.number)
        });
        if (review.verdict != Verdict.NONE) {
            box.append (verdict ());
        }
        box.append (new Granite.HeaderLabel (_("Summary")));
        var summary = new Gtk.TextView () { editable = editable };
        summary.buffer.text = review.summary;
        summary.buffer.changed.connect (() => {
            review.summary = ReviewViews.text_of (summary);
            edited ();
        });
        box.append (ReviewViews.editor (summary, 100, _("Summary")));

        if (review.earlier.length > 0) {
            add_earlier (box, editable);
        }

        box.append (new Granite.HeaderLabel (_("Line Comments")));
        comments = new Gtk.Box (VERTICAL, 12);
        box.append (comments);
        show_comments ();
        if (editable && files.size () > 0) {
            box.append (add_row ());
        }

        var scrolled = new Gtk.ScrolledWindow () { child = box, hscrollbar_policy = NEVER, vexpand = true };
        append (scrolled);
        append (new Gtk.Separator (HORIZONTAL));

        var bar = new Gtk.Box (VERTICAL, 6) {
            margin_start = 12, margin_end = 12, margin_top = 9, margin_bottom = 9
        };
        if (line.get_parent () != null) {
            ((Gtk.Box) line.get_parent ()).remove (line);
            ((Gtk.Box) actions.get_parent ()).remove (actions);
        }
        var row = new Gtk.Box (HORIZONTAL, 6);
        if (editable) {
            var discard = new Gtk.Button.with_label (_("Discard"));
            discard.clicked.connect (() => discard_requested ());
            row.append (discard);
        }
        actions.hexpand = true;
        row.append (actions);
        bar.append (line);
        bar.append (row);
        append (bar);

        if (editable) {
            offer (choices_for (review));
            say (note ());
        }
    }

    private Gtk.Widget verdict () {
        var box = new Gtk.Box (HORIZONTAL, 6);
        box.append (new Gtk.Label (_("Agent’s verdict:")));
        var said = new Gtk.Label (review.verdict.title ());
        said.add_css_class (Granite.CssClass.CARD);
        said.add_css_class (review.verdict == Verdict.CHANGES ? Granite.CssClass.WARNING : Granite.CssClass.SUCCESS);
        said.margin_start = 3;
        box.append (said);
        return box;
    }

    /* What limits the choices here, or "" */
    private string note () {
        if (review.own && review.service == Service.GITHUB) {
            return _("GitHub doesn’t let you approve your own pull request.");
        }
        if (review.service == Service.GITHUB && review.blocking) {
            return _("Comment Only does not lift your earlier change request.");
        }
        return "";
    }

    private void say (string text) {
        status.label = text;
        status.visible = text != "";
    }

    private void clear_actions () {
        Gtk.Widget? child;
        while ((child = actions.get_first_child ()) != null) {
            actions.remove (child);
        }
    }

    private Gtk.Button button (string label, bool suggested) {
        var made = new Gtk.Button.with_label (label);
        if (suggested) {
            made.add_css_class (Granite.CssClass.SUGGESTED);
        }
        actions.append (made);
        return made;
    }

    /* The suggested choice is put last, where the eye ends */
    private void offer (Choice[] choices, string rest = "") {
        clear_actions ();
        for (var i = choices.length - 1; i >= 0; i--) {
            var choice = choices[i];
            var label = rest != "" ? rest : choice.title ();
            if (choices.length == 1 && rest == "" && review.verdict == Verdict.NONE) {
                label = _("Post Review");
            }
            button (label, i == 0).clicked.connect (() => post_requested (choice));
        }
    }

    /* Something is happening */
    public void show_busy (string text) {
        say (text);
        actions.sensitive = false;
    }

    public void show_moved (string text) {
        moved = true;
        say (text);
        actions.sensitive = true;
        offer ({ Choice.COMMENT }, _("Comment Anyway"));
    }

    public void show_failed (string text) {
        say (text);
        actions.sensitive = true;
        var choices = choices_for (review);
        offer (moved ? new Choice[] { Choice.COMMENT } : choices, choices.length == 1 ? _("Post the Rest") : "");
    }

    /* The review is there; @trouble says what else did not work */
    public void show_posted (string trouble) {
        build ();
        actions.sensitive = true;
        clear_actions ();
        mark.icon_name = trouble == "" ? "process-completed-symbolic" : "dialog-warning-symbolic";
        mark.visible = true;
        var done = review.choice == "" ? _("Posted") : Choice.from_key (review.choice).done ();
        say (trouble != "" ? trouble : "%s.".printf (done));
        var left = false;
        foreach (unowned var item in review.earlier.data) {
            left = left || (item.resolve && !item.resolved);
        }
        if (left) {
            button (_("Resolve the Rest"), false).clicked.connect (() => resolve_requested ());
        }
        button (_("Close"), false).clicked.connect (() => close_requested ());
        button (_("View on %s").printf (review.service.title ()), true).clicked.connect (() => browse_requested ());
    }

    private void add_earlier (Gtk.Box box, bool editable) {
        var done = 0;
        foreach (unowned var item in review.earlier.data) {
            done += item.done ? 1 : 0;
        }
        box.append (new Granite.HeaderLabel (_("Your Earlier Comments")) {
            secondary_text = _("%d of %d done").printf (done, (int) review.earlier.length)
        });
        var list = new Gtk.ListBox () { selection_mode = NONE };
        list.add_css_class (Granite.CssClass.CARD);
        foreach (unowned var item in review.earlier.data) {
            list.append (earlier_row (item, editable));
        }
        box.append (list);
    }

    private Gtk.Widget earlier_row (Earlier item, bool editable) {
        var row = new Gtk.Box (HORIZONTAL, 9) {
            margin_start = 9, margin_end = 9, margin_top = 6, margin_bottom = 6
        };
        row.append (new Gtk.Image.from_icon_name (item.done ? "process-completed-symbolic" : "dialog-warning-symbolic") {
            valign = START
        });
        var words = new Gtk.Box (VERTICAL, 3) { hexpand = true };
        var where = item.path == "" ? _("Summary") : _("%s, line %d").printf (item.path, item.line);
        words.append (new Gtk.Label ("%s · %s".printf (where, item.done ? _("Done") : _("Not done"))) {
            xalign = 0, ellipsize = START
        });
        words.append (ReviewViews.small (item.body));
        if (item.note != "") {
            words.append (ReviewViews.small (item.note));
        }
        row.append (words);
        if (item.resolved) {
            var already = ReviewViews.small (_("Resolved"));
            already.valign = CENTER;
            row.append (already);
        } else if (item.thread != "") {
            var tick = new Gtk.CheckButton.with_label (_("Resolve")) {
                active = item.resolve, sensitive = editable, valign = CENTER
            };
            tick.toggled.connect (() => {
                item.resolve = tick.active;
                edited ();
            });
            row.append (tick);
        }
        return row;
    }

    private void show_comments () {
        Gtk.Widget? child;
        while ((child = comments.get_first_child ()) != null) {
            comments.remove (child);
        }
        if (review.comments.length == 0) {
            comments.append (ReviewViews.small (_("No line comments.")));
        }
        foreach (unowned var comment in review.comments.data) {
            comments.append (card (comment));
        }
    }

    private Gtk.Widget card (Comment comment) {
        var editable = review.state == ReviewState.READY && !comment.posted;
        var box = new Gtk.Box (VERTICAL, 6);
        var top = new Gtk.Box (HORIZONTAL, 9);
        var where = _("%s, line %d").printf (comment.path, comment.line);
        if (comment.side == "LEFT") {
            where = _("%s, removed line %d").printf (comment.path, comment.line);
        }
        top.append (new Gtk.Label (where) { xalign = 0, ellipsize = START, hexpand = true });
        var include = new Gtk.CheckButton.with_label (comment.posted ? _("Posted") : _("Include")) {
            active = comment.include, sensitive = editable
        };
        include.toggled.connect (() => {
            comment.include = include.active;
            edited ();
        });
        top.append (include);
        box.append (top);

        if (comment.context != "") {
            box.append (new CodeSnippet (comment.path, comment.context));
        }

        var body = new Gtk.TextView () { editable = editable };
        body.buffer.text = comment.body;
        body.buffer.changed.connect (() => {
            comment.body = ReviewViews.text_of (body);
            edited ();
        });
        box.append (ReviewViews.editor (body, 48, _("Comment on %s").printf (where)));
        return box;
    }

    /* A comment of the person's own, on a line the diff shows */
    private Gtk.Widget add_row () {
        string[] paths = {};
        files.foreach ((path, file) => paths += path);
        qsort_with_data<string> (paths, sizeof (string), (a, b) => strcmp (a, b));
        var path = new Gtk.DropDown.from_strings (paths) { hexpand = true };
        path.update_property (Gtk.AccessibleProperty.LABEL, _("File"), -1);
        var line = new Gtk.SpinButton.with_range (1, 1000000, 1) { tooltip_text = _("Line") };
        line.update_property (Gtk.AccessibleProperty.LABEL, _("Line"), -1);
        var add = new Gtk.Button.with_label (_("Add Comment"));
        var refused = ReviewViews.small (_("That line is not in the changes. Comments can go on lines the diff shows."));
        refused.visible = false;
        add.clicked.connect (() => {
            var chosen = paths[path.selected];
            var at = line.get_value_as_int ();
            unowned var file = files[chosen];
            refused.visible = !file.has (at, "RIGHT");
            if (!refused.visible) {
                review.comments.add (new Comment () {
                    path = chosen, line = at, context = file.context (at, "RIGHT")
                });
                show_comments ();
                edited ();
            }
        });
        var row = new Gtk.Box (HORIZONTAL, 6);
        row.append (path);
        row.append (line);
        row.append (add);
        var box = new Gtk.Box (VERTICAL, 6);
        box.append (row);
        box.append (refused);
        return box;
    }
}
