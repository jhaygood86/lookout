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

/* The agent's review, for the person to change before any of it is posted. */
public class Lookout.ReviewEditor : Gtk.Box {
    public signal void post_requested ();
    public signal void discard_requested ();
    /* Something was changed and is worth keeping */
    public signal void edited ();

    public Review review { get; private set; }
    private HashTable<string, Diff.File> files;
    private Gtk.Box comments = new Gtk.Box (VERTICAL, 12);
    private Gtk.Label status = new Gtk.Label (null) { xalign = 0, wrap = true, max_width_chars = 60, visible = false };
    private Gtk.Button post;

    public ReviewEditor (Review review, string diff) {
        Object (orientation: Gtk.Orientation.VERTICAL);
        this.review = review;
        files = Diff.parse (diff);
        var editable = review.state == ReviewState.READY;
        var box = ReviewViews.page ();

        box.append (new Granite.HeaderLabel (review.title) {
            secondary_text = "%s #%lld".printf (review.repo, review.number)
        });
        box.append (new Granite.HeaderLabel (_("Summary")));
        var summary = new Gtk.TextView () { editable = editable };
        summary.buffer.text = review.summary;
        summary.buffer.changed.connect (() => {
            review.summary = ReviewViews.text_of (summary);
            edited ();
        });
        box.append (ReviewViews.editor (summary, 100, _("Summary")));

        box.append (new Granite.HeaderLabel (_("Line Comments")));
        box.append (comments);
        show_comments ();
        if (editable && files.size () > 0) {
            box.append (add_row ());
        }

        var scrolled = new Gtk.ScrolledWindow () { child = box, hscrollbar_policy = NEVER, vexpand = true };
        append (scrolled);
        append (new Gtk.Separator (HORIZONTAL));

        var bar = new Gtk.Box (HORIZONTAL, 6) {
            margin_start = 12, margin_end = 12, margin_top = 9, margin_bottom = 9
        };
        var discard = new Gtk.Button.with_label (_("Discard"));
        discard.clicked.connect (() => discard_requested ());
        post = new Gtk.Button.with_label (_("Post Review")) { visible = editable };
        post.add_css_class (Granite.CssClass.SUGGESTED);
        post.clicked.connect (() => post_requested ());
        status.hexpand = true;
        var spacer = new Gtk.Box (HORIZONTAL, 0) { hexpand = true };
        bar.append (discard);
        bar.append (status);
        bar.append (spacer);
        bar.append (post);
        append (bar);
    }

    /* What went wrong, or what is happening */
    public void show_status (string text, bool busy, string post_label = "") {
        status.label = text;
        status.visible = text != "";
        post.sensitive = !busy;
        post.label = post_label != "" ? post_label : _("Post Review");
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
