/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* One tab of the Following window: whether the service is in the panel, what of it is followed and where each
 * repository is checked out. */
public abstract class Lookout.ServicePage : Gtk.Box {
    public Store following { get; construct; }
    public FollowingView view { get; private set; }
    public Service service { get; construct; }
    /* The git to clone with */
    public string git { get; set; default = "git"; }

    /* The person turned this service on or off */
    public signal void panel_changed (bool shown);

    private GenericArray<FollowGroup> groups = new GenericArray<FollowGroup> ();
    private bool loaded = false;
    private Gtk.Box agent_settings = new Gtk.Box (VERTICAL, 6) {
        visible = false, margin_start = 12, margin_end = 12, margin_top = 9
    };
    private Gtk.DropDown ask_drop = new Gtk.DropDown.from_strings ({}) { valign = CENTER };
    private AgentTasks.Agent[] agents = {};
    private AgentTasks? tasks = null;
    private bool filling = false;

    /* Makes sure the service's tool is there */
    protected abstract async void prepare () throws Error;
    protected abstract async GenericArray<FollowGroup> candidates () throws Error;
    /* The key to follow for what was typed */
    protected abstract async string find (string text) throws Error;
    /* What git signs in with: a helper or a token */
    protected abstract async void credential (string repo, out string? helper, out string? token, out bool ssh)
        throws Error;

    construct {
        orientation = VERTICAL;

        var toggle = new Gtk.Switch () {
            valign = CENTER,
            active = following.setting ("panel-" + service.to_key (), Panel.default_for (service)) == "yes"
        };
        var label = new Gtk.Label (_("Show %s in the panel").printf (service.title ())) {
            xalign = 0,
            hexpand = true
        };
        toggle.update_property (Gtk.AccessibleProperty.LABEL, label.label, -1);
        var words = new Gtk.Box (VERTICAL, 0) {
            hexpand = true
        };
        words.append (label);
        if (service == AZURE) {
            var note = new Gtk.Label (_("Downloads the Azure CLI, about 750 MB")) { xalign = 0 };
            note.add_css_class (Granite.CssClass.DIM);
            note.add_css_class (Granite.CssClass.SMALL);
            words.append (note);
        }
        var header = new Gtk.Box (HORIZONTAL, 12) {
            margin_start = 12,
            margin_end = 12,
            margin_top = 12
        };
        header.append (words);
        header.append (toggle);
        append (header);

        var ask = new Gtk.Box (HORIZONTAL, 12);
        ask.append (new Gtk.Label (_("Ask Agent uses")) { xalign = 0, hexpand = true });
        ask_drop.update_property (Gtk.AccessibleProperty.LABEL, _("Ask Agent uses"), -1);
        ask.append (ask_drop);
        var everything = new Gtk.Box (HORIZONTAL, 12);
        everything.append (new Gtk.Label (_("Review instructions for everything")) { xalign = 0, hexpand = true });
        var edit = new Gtk.Button.with_label (_("Edit…"));
        edit.clicked.connect (() => edit_instructions (""));
        everything.append (edit);
        agent_settings.append (ask);
        agent_settings.append (everything);
        append (agent_settings);

        view = new FollowingView (service) { vexpand = true };
        append (view);

        toggle.notify["active"].connect (() => {
            following.set_setting ("panel-" + service.to_key (), toggle.active ? "yes" : "no");
            panel_changed (toggle.active);
            if (toggle.active) {
                load.begin ();
            }
        });

        view.instructions_requested.connect ((row) => edit_instructions (row.key));
        ask_drop.notify["selected"].connect (() => {
            if (!filling && ask_drop.selected <= agents.length) {
                following.set_setting ("ask-agent", ask_drop.selected == 0 ? "" : agents[ask_drop.selected - 1].id);
            }
        });
        view.follow_changed.connect ((row, on) => {
            row.following = on;
            following.set_following (service, row.key, on);
        });
        view.searched.connect ((text) => search.begin (text));
        view.choose_folder_requested.connect ((row) => choose_folder.begin (row));
        view.check_out_requested.connect ((row) => check_out.begin (row));
        view.forget_folder_requested.connect ((row) => {
            following.set_checkout (service, row.key, null);
            row.checkout = "";
            view.show_groups (groups);
        });
        view.open_folder_requested.connect ((row) => {
            var checkout = following.checkout (service, row.key);
            if (checkout != null) {
                Actions.open_folder (checkout.access_path);
            }
        });
    }

    /* Shows what needs Orbylis Desktop's agent service, once it is known to be there */
    public void set_agents (AgentTasks.Agent[] available, AgentTasks? service_of_tasks = null) {
        tasks = service_of_tasks;
        agents = available;
        filling = true;
        string[] names = { _("System default") };
        uint selected = 0;
        var chosen = following.setting ("ask-agent");
        for (var i = 0; i < agents.length; i++) {
            names += agents[i].name;
            if (agents[i].id == chosen) {
                selected = i + 1;
            }
        }
        ask_drop.model = new Gtk.StringList (names);
        ask_drop.selected = selected;
        filling = false;
        agent_settings.visible = true;
        view.can_review = true;
        view.show_groups (groups);
    }

    private void edit_instructions (string scope) {
        var window = new Gtk.Window () {
            title = "Lookout", default_width = 460, modal = true, transient_for = (Gtk.Window) get_root ()
        };
        string above, agent, model;
        Instructions.inherited (following, service, scope, out above, out agent, out model);
        var editor = new InstructionsEditor (scope, above, following.instructions (service, scope), agents);
        if (tasks != null) {
            ModelLoader.connect_to (editor.models, tasks);
            editor.ask_models ();
        }
        editor.cancelled.connect (() => window.destroy ());
        editor.save_requested.connect ((level) => {
            following.set_instructions (service, scope, level);
            window.destroy ();
        });
        FlatWindow.cover (window, editor);
        window.present ();
    }

    /* Loads once, when the tab is first seen and its service is on */
    public void show_first () {
        if (!loaded && following.setting ("panel-" + service.to_key (), Panel.default_for (service)) == "yes") {
            load.begin ();
        } else if (!loaded) {
            view.show_status (_("Turn this on to choose what to follow."), false);
        }
    }

    public async void load () {
        loaded = true;
        try {
            view.show_status (service == AZURE ? _("Getting ready. The first time takes a few minutes.")
                                               : _("Getting ready…"), true);
            yield prepare ();
            view.show_status (_("Loading…"), true);
            groups = yield candidates ();
            yield check_folders ();
            view.show_groups (groups);
            view.show_status (groups.length == 0 ? _("Nothing found to follow.") : "", false);
        } catch (Error e) {
            loaded = false;
            view.show_status (e.message, false);
        }
    }

    /* Says which checkouts have moved or gone */
    private async void check_folders () {
        for (var i = 0; i < groups.length; i++) {
            foreach (unowned var row in groups[i].rows.data) {
                var checkout = row.repository ? following.checkout (service, row.key) : null;
                if (checkout == null) {
                    continue;
                }
                row.checkout = checkout.real_path;
                row.checkout_missing = Checkouts.remote_for (checkout.access_path, service, row.key) == null;
                try {
                    var real = yield Paths.real (yield Bus.get (BusType.SESSION), checkout.access_path);
                    if (!row.checkout_missing && real != checkout.real_path) {
                        row.checkout = real;
                        following.set_checkout (service, row.key, new Checkout () {
                            access_path = checkout.access_path, real_path = real
                        });
                    }
                } catch (Error e) {
                    debug ("%s", e.message);
                }
            }
        }
    }

    private async void search (string text) {
        if (text == "") {
            return;
        }
        try {
            view.show_status (_("Looking…"), true);
            yield prepare ();
            var key = yield find (text);
            following.set_following (service, key, true);
            yield load ();
        } catch (Error e) {
            view.show_status (e.message, false);
        }
    }

    private async File? pick_folder (string title, string start) throws Error {
        var dialog = new Gtk.FileDialog () { title = title };
        if (start != "") {
            dialog.initial_folder = File.new_for_path (start);
        }
        try {
            return yield dialog.select_folder ((Gtk.Window) get_root (), null);
        } catch (Gtk.DialogError.DISMISSED e) {
            return null;
        }
    }

    /* Remembers @folder as the checkout of the row's repository, if it is one */
    public async void use_folder (Followable row, string folder) throws Error {
        var real = yield Paths.real (yield Bus.get (BusType.SESSION), folder);
        if (Checkouts.remote_for (folder, service, row.key) == null) {
            throw new IOError.NOT_FOUND (_("%s is not a checkout of %s").printf (real, row.key));
        }
        following.set_checkout (service, row.key, new Checkout () { access_path = folder, real_path = real });
        row.checkout = real;
        row.checkout_missing = false;
        view.show_groups (groups);
        view.show_status ("", false);
    }

    private async void choose_folder (Followable row) {
        try {
            var folder = yield pick_folder (_("Choose the checkout of %s").printf (row.key), row.checkout);
            if (folder != null) {
                yield use_folder (row, folder.get_path ());
            }
        } catch (Error e) {
            view.show_status (e.message, false);
        }
    }

    /* Clones the row's repository into a folder under @parent */
    public async void clone_into (Followable row, string parent) throws Error {
        view.show_status (_("Checking out %s…").printf (row.key), true);
        yield prepare ();
        string? helper, token;
        bool ssh;
        yield credential (row.key, out helper, out token, out ssh);
        var target = yield Checkouts.clone (git, service, row.key, parent, ssh, helper, token);
        yield use_folder (row, target);
    }

    private async void check_out (Followable row) {
        try {
            var parent = yield pick_folder (
                _("Choose where to check out %s").printf (row.key), following.setting ("parent")
            );
            if (parent == null) {
                return;
            }
            var real = yield Paths.real (yield Bus.get (BusType.SESSION), parent.get_path ());
            following.set_setting ("parent", real);
            yield clone_into (row, parent.get_path ());
        } catch (Error e) {
            view.show_status (e.message, false);
        }
    }
}

public class Lookout.GitHubPage : ServicePage {
    public Tool tool { get; construct; }
    private GitHub client;

    public GitHubPage (Store following, Tool tool, Store state) {
        Object (service: Service.GITHUB, following: following, tool: tool);
        client = new GitHub (tool.program, following, state);
    }

    protected override async void prepare () throws Error {
        yield tool.ensure ();
    }

    protected override async GenericArray<FollowGroup> candidates () throws Error {
        return yield client.candidates ();
    }

    protected override async string find (string text) throws Error {
        return yield client.find (text);
    }

    protected override async void credential (string repo, out string? helper, out string? token, out bool ssh)
            throws Error {
        var config = Path.build_filename (Environment.get_home_dir (), ".config", "gh");
        helper = "!GH_CONFIG_DIR=%s %s auth git-credential".printf (Shell.quote (config), Shell.quote (tool.program));
        token = null;
        var command = new Command ();
        command.setenv ("GH_CONFIG_DIR", config);
        try {
            ssh = (yield command.run ({ tool.program, "config", "get", "git_protocol" })).strip () == "ssh";
        } catch (Error e) {
            ssh = false;
        }
    }
}

public class Lookout.AzurePage : ServicePage {
    public Tool tool { get; construct; }
    public AzureLogin login { get; construct; }
    public AzureDevOps client { get; construct; }
    /* Whether to set clones up for SSH, which the portal cannot tell us */
    private Gtk.CheckButton use_ssh;

    public AzurePage (Store following, Tool tool, AzureLogin login, AzureDevOps client) {
        Object (service: Service.AZURE, following: following, tool: tool, login: login, client: client);
    }

    construct {
        use_ssh = new Gtk.CheckButton.with_label (_("Set up new checkouts to use SSH")) {
            active = following.setting ("azure-ssh") == "yes",
            margin_start = 12,
            margin_bottom = 12
        };
        use_ssh.toggled.connect (() => following.set_setting ("azure-ssh", use_ssh.active ? "yes" : "no"));
        append (use_ssh);

        view.add_account_requested.connect (() => sign_in.begin (null));
        view.sign_in_requested.connect ((group) => sign_in.begin (group.tenant));
        view.account_chosen.connect ((row, index) => choose.begin (row.key, index));
    }

    private async void choose (string organization, int index) {
        var ways = yield client.ways (organization);
        if (index >= 0 && index < ways.length) {
            following.set_route (organization, new Route () {
                account = ways[index].account, tenant = ways[index].tenant
            });
            yield load ();
        }
    }

    private async void sign_in (string? tenant) {
        try {
            view.show_status (_("Getting ready…"), true);
            yield prepare ();
            view.show_status (_("Sign in in your browser to continue…"), true);
            yield login.sign_in (tenant);
            yield client.discover (true);
            yield load ();
        } catch (Error e) {
            view.show_status (e.message, false);
        }
    }

    protected override async void prepare () throws Error {
        yield tool.ensure ();
    }

    protected override async GenericArray<FollowGroup> candidates () throws Error {
        return yield client.candidates ();
    }

    protected override async string find (string text) throws Error {
        yield client.find (text);
        return text;
    }

    protected override async void credential (string repo, out string? helper, out string? token, out bool ssh)
            throws Error {
        var organization = repo.split ("/")[0];
        yield client.discover ();
        var reach = yield client.route (organization);
        if (reach == null) {
            throw new IOError.NOT_FOUND (_("No signed-in account reaches %s").printf (organization));
        }
        helper = null;
        token = yield login.token (reach.account, reach.tenant, "ado");
        ssh = use_ssh.active;
    }
}
