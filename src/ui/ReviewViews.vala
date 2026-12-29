/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* The screens of a background review. They draw what they are given; what the buttons do is the caller's. */
namespace Lookout.ReviewViews {
    public string state_text (Review review) {
        switch (review.state) {
            case PREPARING: return _("Making a private copy…");
            case RUNNING:
                if (review.message == "asking") {
                    return _("Waiting for your permission");
                }
                return review.message == "queued" ? _("Waiting for its turn") : _("Reviewing…");
            case READY: return review.verdict == Verdict.NONE ? _("Ready for you") : review.verdict.title ();
            case POSTED:
                if (review.updated ()) {
                    return _("Updated since your review");
                }
                return review.choice == "" ? _("Posted") : Choice.from_key (review.choice).done ();
            default: return _("Failed");
        }
    }

    public string state_icon (Review review) {
        if (review.updated ()) {
            return "view-refresh-symbolic";
        }
        switch (review.state) {
            case PREPARING:
            case RUNNING: return "content-loading-symbolic";
            case READY: return "document-edit-symbolic";
            case POSTED: return "process-completed-symbolic";
            default: return "process-error-symbolic";
        }
    }

    public Gtk.Label small (string text) {
        var label = new Gtk.Label (text) { xalign = 0, wrap = true, max_width_chars = 48 };
        label.add_css_class (Granite.CssClass.SMALL);
        label.add_css_class (Granite.CssClass.DIM);
        return label;
    }

    /* A box to write in */
    public Gtk.Widget editor (Gtk.TextView view, int height, string described) {
        view.wrap_mode = WORD_CHAR;
        view.top_margin = view.bottom_margin = 6;
        view.left_margin = view.right_margin = 9;
        view.accepts_tab = false;
        view.update_property (Gtk.AccessibleProperty.LABEL, described, -1);
        var scrolled = new Gtk.ScrolledWindow () {
            child = view,
            hscrollbar_policy = NEVER,
            min_content_height = height,
            max_content_height = height * 3,
            propagate_natural_height = true
        };
        var frame = new Gtk.Frame (null) { child = scrolled };
        frame.add_css_class (Granite.CssClass.CARD);
        return frame;
    }

    public string text_of (Gtk.TextView view) {
        Gtk.TextIter start, end;
        view.buffer.get_bounds (out start, out end);
        return view.buffer.get_text (start, end, false);
    }

    private Gtk.Box page () {
        return new Gtk.Box (VERTICAL, 9) {
            margin_start = 12, margin_end = 12, margin_top = 12, margin_bottom = 12
        };
    }
}

/* What one level says about reviews, under what it is handed from above: added to that, or instead of it. */
public class Lookout.InstructionsFields : Gtk.Box {
    private Gtk.TextView own = new Gtk.TextView ();
    private Gtk.CheckButton instead = new Gtk.CheckButton.with_label (_("Replace them with my own"));

    public string text {
        owned get { return ReviewViews.text_of (own).strip (); }
    }
    public bool replace {
        get { return instead.active; }
    }

    /* @above is null for the outermost level, which has nothing over it */
    public InstructionsFields (string? above, Instructions.Level level) {
        Object (orientation: Gtk.Orientation.VERTICAL, spacing: 9);
        own.buffer.text = level.text;

        if (above != null) {
            append (new Granite.HeaderLabel (_("Inherited instructions")));
            var said = ReviewViews.small (above != "" ? above : _("None set."));
            said.selectable = above != "";
            said.margin_start = said.margin_end = said.margin_top = said.margin_bottom = 9;
            var frame = new Gtk.Frame (null) {
                child = new Gtk.ScrolledWindow () {
                    child = said,
                    hscrollbar_policy = NEVER,
                    max_content_height = 120,
                    propagate_natural_height = true
                }
            };
            append (frame);

            var add = new Gtk.CheckButton.with_label (_("Add to them")) { active = !level.replace };
            instead.group = add;
            instead.active = level.replace;
            // What is replaced is not sent, and looks it
            instead.toggled.connect (() => said.opacity = instead.active ? 0.4 : 1.0);
            said.opacity = instead.active ? 0.4 : 1.0;
            var choice = new Gtk.Box (HORIZONTAL, 18);
            choice.append (add);
            choice.append (instead);
            append (choice);
        }
        append (ReviewViews.editor (own, 80, _("Your instructions")));
    }
}

/* Which model the chosen agent reviews with. Hidden until the models are known, and keeps what was saved meanwhile. */
public class Lookout.ModelDrop : Gtk.Box {
    /* The models of @agent are wanted: answer with set_models () */
    public signal void wanted (string agent);

    public string model { get; private set; default = ""; }

    private Gtk.DropDown drop;
    private AgentTasks.Model[] models = {};
    private string agent = "";
    /* What was saved, and the agent it was saved for */
    private string saved_agent = "";
    private string saved = "";
    private bool filling = false;

    construct {
        orientation = VERTICAL;
        spacing = 6;
        visible = false;
        drop = new Gtk.DropDown (null, null) { halign = START };
        drop.factory = labels ();
        drop.header_factory = headers ();
        drop.update_property (Gtk.AccessibleProperty.LABEL, _("Model"), -1);
        drop.notify["selected"].connect (() => {
            if (!filling && drop.selected < models.length) {
                model = models[drop.selected].id;
            }
        });
        append (new Granite.HeaderLabel (_("Model")));
        append (drop);
    }

    public ModelDrop (string saved_agent, string saved) {
        Object ();
        this.saved_agent = saved_agent;
        this.saved = saved;
    }

    /* Shows @next's models, or none when no agent is chosen. Ask after connecting to wanted (). */
    public void show_agent (string next) {
        agent = next;
        model = agent != "" && agent == saved_agent ? saved : "";
        models = {};
        visible = false;
        if (agent != "") {
            wanted (agent);
        }
    }

    public void set_models (string of, AgentTasks.Model[] available, string preferred) {
        if (of != agent || available.length == 0) {
            return;
        }
        var usual = new AgentTasks.Model () { name = _("Default") };
        foreach (var entry in available) {
            if (entry.id == preferred) {
                usual.name = _("Default (%s)").printf (entry.name);
            }
        }
        models = { usual };
        var found = model == "";
        foreach (var entry in available) {
            models += entry;
            found = found || entry.id == model;
        }
        // One chosen before that is not offered now is kept
        if (!found) {
            var colon = model.index_of_char (':');
            models += new AgentTasks.Model () {
                id = model, name = model.substring (colon + 1), group = model.has_prefix ("local:") ? "local" : "cloud"
            };
        }

        filling = true;
        var groups = new GLib.ListStore (typeof (GLib.ListStore));
        GLib.ListStore? group = null;
        uint selected = 0;
        for (var i = 0; i < models.length; i++) {
            if (group == null || models[i].group != models[i - 1].group) {
                group = new GLib.ListStore (typeof (AgentTasks.Model));
                groups.append (group);
            }
            group.append (models[i]);
            if (models[i].id == model) {
                selected = i;
            }
        }
        // A flattened list of lists, so the drop-down can head each group
        drop.model = new Gtk.FlattenListModel (groups);
        drop.selected = selected;
        filling = false;
        visible = true;
    }

    private static Gtk.ListItemFactory labels () {
        var factory = new Gtk.SignalListItemFactory ();
        factory.setup.connect ((item) => {
            ((Gtk.ListItem) item).child = new Gtk.Label (null) { halign = START, xalign = 0 };
        });
        factory.bind.connect ((item) => {
            var row = (Gtk.ListItem) item;
            ((Gtk.Label) row.child).label = ((AgentTasks.Model) row.item).name;
        });
        return factory;
    }

    private static Gtk.ListItemFactory headers () {
        var factory = new Gtk.SignalListItemFactory ();
        factory.setup.connect ((item) => {
            var label = new Gtk.Label (null) { halign = START, xalign = 0 };
            label.add_css_class (Granite.CssClass.SMALL);
            label.add_css_class (Granite.CssClass.DIM);
            ((Gtk.ListHeader) item).child = label;
        });
        factory.bind.connect ((item) => {
            var header = (Gtk.ListHeader) item;
            var label = (Gtk.Label) header.child;
            switch (((AgentTasks.Model) header.item).group) {
                case "cloud": label.label = _("Online"); break;
                case "older": label.label = _("Earlier Versions"); break;
                case "local": label.label = _("On This Computer"); break;
                default: label.label = ""; break;
            }
            label.visible = label.label != "";
        });
        return factory;
    }
}

/* Before a review is started: who does it, what they will be told, and whether to remember that. */
public class Lookout.SendSheet : Gtk.Box {
    /* @save asks for @level to be remembered for the repository, not only used this once */
    public signal void start_requested (string agent, Instructions.Level level, bool save, bool fresh);
    public signal void cancelled ();

    private Gtk.DropDown agent_drop;
    private AgentTasks.Agent[] agents = {};
    public ModelDrop models { get; private set; }

    public SendSheet (string what, string repo, AgentTasks.Agent[] available, string preferred, string above,
                      Instructions.Level level, bool again = false, string preferred_model = "") {
        Object (orientation: Gtk.Orientation.VERTICAL);
        var box = ReviewViews.page ();
        box.append (new Granite.HeaderLabel (what) { secondary_text = _(
            "The agent works on a private copy in a sandbox. It may build and test the code, with internet access."
        ) });

        var fresh = new Gtk.CheckButton.with_label (_("Fresh review"));
        if (again) {
            var check = new Gtk.CheckButton.with_label (_("Check what you asked for")) { active = true };
            fresh.group = check;
            box.append (choice_of (check, _("Was it done, without new problems?")));
            box.append (choice_of (fresh, _("Review it all again, and check that too")));
        }

        string[] names = {};
        uint selected = 0;
        foreach (var agent in available) {
            if (!agent.runs_tasks) {
                continue;
            }
            if (agent.id == preferred || (preferred == "" && agent.is_default)) {
                selected = agents.length;
            }
            agents += agent;
            names += agent.name;
        }
        agent_drop = new Gtk.DropDown.from_strings (names) { selected = selected, halign = START };
        agent_drop.update_property (Gtk.AccessibleProperty.LABEL, _("Agent"), -1);
        box.append (new Granite.HeaderLabel (_("Agent")));
        box.append (agent_drop);
        models = new ModelDrop (preferred, preferred_model);
        box.append (models);
        agent_drop.notify["selected"].connect (ask_models);

        var fields = new InstructionsFields (above, level);
        box.append (fields);
        var save = new Gtk.Switch () { valign = CENTER };
        save.update_property (Gtk.AccessibleProperty.LABEL, _("Save for %s").printf (repo), -1);
        var words = new Gtk.Box (VERTICAL, 0) { hexpand = true };
        words.append (new Gtk.Label (_("Save for %s").printf (repo)) { xalign = 0, ellipsize = MIDDLE });
        var note = ReviewViews.small (_("Only for this review."));
        words.append (note);
        save.notify["active"].connect (() => note.label = save.active
            ? _("Used for this and later reviews of the repository.") : _("Only for this review."));
        var remember = new Gtk.Box (HORIZONTAL, 12);
        remember.append (words);
        remember.append (save);
        box.append (remember);

        var cancel = new Gtk.Button.with_label (_("Cancel"));
        cancel.clicked.connect (() => cancelled ());
        var start = new Gtk.Button.with_label (_("Start Review")) { sensitive = agents.length > 0 };
        start.add_css_class (Granite.CssClass.SUGGESTED);
        start.clicked.connect (() => start_requested (
            agents[agent_drop.selected].id,
            new Instructions.Level () {
                text = fields.text, replace = fields.replace, agent = level.agent, model = level.model
            },
            save.active, fresh.active
        ));
        if (agents.length == 0) {
            box.append (ReviewViews.small (_("No installed agent can review. Claude Code, Codex and Antigravity can.")));
        }
        var buttons = new Gtk.Box (HORIZONTAL, 6) { halign = END };
        buttons.append (cancel);
        buttons.append (start);
        box.append (buttons);
        append (box);
    }

    /* Asks for the chosen agent's models; called once models.wanted () is connected */
    public void ask_models () {
        if (agent_drop.selected < agents.length) {
            models.show_agent (agents[agent_drop.selected].id);
        }
    }

    private static Gtk.Widget choice_of (Gtk.CheckButton button, string meaning) {
        var box = new Gtk.Box (VERTICAL, 0);
        box.append (button);
        var said = ReviewViews.small (meaning);
        said.margin_start = 24;
        box.append (said);
        return box;
    }
}

/* Every review, newest first. */
public class Lookout.ReviewList : Gtk.Box {
    public signal void open_requested (Review review);
    public signal void stop_requested (Review review);
    public signal void discard_requested (Review review);
    public signal void browse_requested (Review review);
    public signal void rereview_requested (Review review);

    private Gtk.Box body = ReviewViews.page ();

    construct {
        orientation = VERTICAL;
        append (new Gtk.ScrolledWindow () { child = body, hscrollbar_policy = NEVER, vexpand = true });
    }

    public void show_reviews (GenericArray<Review> reviews) {
        Gtk.Widget? child;
        while ((child = body.get_first_child ()) != null) {
            body.remove (child);
        }
        if (reviews.length == 0) {
            body.append (ReviewViews.small (_("Choose “Review with AI” on a pull request in the panel.")));
            return;
        }
        var list = new Gtk.ListBox () { selection_mode = NONE };
        list.add_css_class (Granite.CssClass.CARD);
        foreach (unowned var review in reviews.data) {
            list.append (row (review, review.updated () && !followed_up (reviews, review)));
        }
        body.append (list);
    }

    private Gtk.Widget row (Review review, bool again) {
        var box = new Gtk.Box (HORIZONTAL, 9) {
            margin_start = 9, margin_end = 9, margin_top = 6, margin_bottom = 6
        };
        box.append (new Gtk.Image.from_icon_name (ReviewViews.state_icon (review)));
        var words = new Gtk.Box (VERTICAL, 0) { hexpand = true, valign = CENTER };
        words.append (new Gtk.Label (review.title != "" ? review.title : review.url) { xalign = 0, ellipsize = END });
        var said = "%s #%lld · %s".printf (review.repo, review.number, ReviewViews.state_text (review));
        if (review.state == FAILED && review.message != "") {
            said = "%s #%lld · %s".printf (review.repo, review.number, review.message);
        }
        words.append (ReviewViews.small (said));
        box.append (words);

        if (review.state == READY) {
            var open = new Gtk.Button.with_label (_("Edit and Post…")) { valign = CENTER };
            open.clicked.connect (() => open_requested (review));
            box.append (open);
        } else if (review.state == POSTED) {
            var see = new Gtk.Button.with_label (_("View on %s").printf (review.service.title ())) { valign = CENTER };
            see.clicked.connect (() => browse_requested (review));
            box.append (see);
            if (again) {
                var redo = new Gtk.Button.with_label (_("Re-Review…")) { valign = CENTER };
                redo.clicked.connect (() => rereview_requested (review));
                box.append (redo);
            }
        }
        var last = new Gtk.Button.from_icon_name (review.state.working () ? "process-stop-symbolic" : "edit-delete-symbolic") {
            tooltip_text = review.state.working () ? _("Stop") : _("Discard"),
            valign = CENTER
        };
        last.add_css_class (Granite.STYLE_CLASS_FLAT);
        last.clicked.connect (() => {
            if (review.state.working ()) {
                stop_requested (review);
            } else {
                discard_requested (review);
            }
        });
        box.append (last);
        return box;
    }
}

/* What the reviewing agent is told at one level: everything, an owner, a project or a repository. */
public class Lookout.InstructionsEditor : Gtk.Box {
    public signal void save_requested (Instructions.Level level);
    public signal void cancelled ();

    public ModelDrop models { get; private set; }
    private Gtk.DropDown drop;
    private string[] ids = {};

    /* @above is what the levels over @scope say */
    public InstructionsEditor (string scope, string above, Instructions.Level level, AgentTasks.Agent[] agents) {
        Object (orientation: Gtk.Orientation.VERTICAL);
        var box = ReviewViews.page ();
        box.append (new Granite.HeaderLabel (
            scope == "" ? _("Review instructions for everything") : _("Review instructions for %s").printf (scope)
        ));
        var fields = new InstructionsFields (scope == "" ? null : above, level);
        box.append (fields);

        string[] names = { scope == "" ? _("System default") : _("Same as above") };
        ids = { "" };
        uint selected = 0;
        foreach (var agent in agents) {
            if (agent.runs_tasks) {
                if (agent.id == level.agent) {
                    selected = ids.length;
                }
                ids += agent.id;
                names += agent.name;
            }
        }
        // One chosen before that is not installed now is kept
        if (level.agent != "" && selected == 0) {
            selected = ids.length;
            ids += level.agent;
            names += level.agent;
        }
        drop = new Gtk.DropDown.from_strings (names) { selected = selected, halign = START };
        drop.update_property (Gtk.AccessibleProperty.LABEL, _("Review agent"), -1);
        box.append (new Granite.HeaderLabel (_("Review agent")));
        box.append (drop);
        models = new ModelDrop (level.agent, level.model);
        box.append (models);
        drop.notify["selected"].connect (ask_models);

        var cancel = new Gtk.Button.with_label (_("Cancel"));
        cancel.clicked.connect (() => cancelled ());
        var save = new Gtk.Button.with_label (_("Save"));
        save.add_css_class (Granite.CssClass.SUGGESTED);
        save.clicked.connect (() => save_requested (new Instructions.Level () {
            text = fields.text, replace = fields.replace, agent = ids[drop.selected], model = models.model
        }));
        var buttons = new Gtk.Box (HORIZONTAL, 6) { halign = END };
        buttons.append (cancel);
        buttons.append (save);
        box.append (buttons);
        append (box);
    }

    /* Asks for the chosen agent's models; called once models.wanted () is connected */
    public void ask_models () {
        models.show_agent (ids[drop.selected]);
    }
}

/* Fills a ModelDrop from the agent task service whenever it asks */
namespace Lookout.ModelLoader {
    public void connect_to (ModelDrop drop, AgentTasks tasks) {
        drop.wanted.connect ((of, agent) => fill.begin (of, tasks, agent));
    }

    private async void fill (ModelDrop drop, AgentTasks tasks, string agent) {
        try {
            string preferred;
            var models = yield tasks.models (agent, out preferred);
            drop.set_models (agent, models, preferred);
        } catch (Error e) {
            debug ("Could not list the models of %s: %s", agent, e.message);
        }
    }
}
