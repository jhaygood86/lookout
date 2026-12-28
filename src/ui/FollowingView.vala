/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* The list of what can be followed in one service. */
public class Lookout.FollowingView : Gtk.Box {
    public signal void follow_changed (Followable row, bool following);
    public signal void choose_folder_requested (Followable row);
    public signal void check_out_requested (Followable row);
    public signal void forget_folder_requested (Followable row);
    public signal void open_folder_requested (Followable row);
    public signal void account_chosen (Followable row, int account);
    public signal void sign_in_requested (FollowGroup group);
    public signal void add_account_requested ();
    public signal void searched (string text);
    public signal void instructions_requested (Followable row);

    /* Whether this system can review in the background */
    public bool can_review { get; set; default = false; }

    public Service service { get; construct; }

    private Gtk.Box list;
    private Gtk.Box status;
    private Gtk.Spinner spinner;
    private Gtk.Label status_text;

    /* What is happening or went wrong; empty to say nothing */
    public void show_status (string text, bool busy) {
        status.visible = text != "";
        status_text.label = text;
        spinner.visible = spinner.spinning = busy;
    }

    public FollowingView (Service service) {
        Object (service: service, orientation: Gtk.Orientation.VERTICAL, spacing: 12);
    }

    construct {
        margin_start = margin_end = 12;
        margin_top = margin_bottom = 12;

        var search = new Gtk.SearchEntry () {
            placeholder_text = service == Service.GITHUB ? _("owner or owner/repository") : _("Organization")
        };
        search.activate.connect (() => searched (search.text.strip ()));
        append (search);

        spinner = new Gtk.Spinner ();
        status_text = new Gtk.Label (null) {
            xalign = 0,
            wrap = true,
            max_width_chars = 50,
            hexpand = true,
            selectable = true
        };
        status = new Gtk.Box (HORIZONTAL, 9) {
            visible = false
        };
        status.append (spinner);
        status.append (status_text);
        append (status);

        list = new Gtk.Box (VERTICAL, 12);
        append (new Gtk.ScrolledWindow () {
            child = list,
            hscrollbar_policy = NEVER,
            vexpand = true
        });

        if (service == Service.AZURE) {
            var add = new Gtk.Button.with_label (_("Add Account…")) {
                halign = START
            };
            add.clicked.connect (() => add_account_requested ());
            append (add);
        }
    }

    public void show_groups (GenericArray<FollowGroup> groups) {
        Gtk.Widget? child;
        while ((child = list.get_first_child ()) != null) {
            list.remove (child);
        }

        for (var i = 0; i < groups.length; i++) {
            add_group (groups[i]);
        }
    }

    private void add_group (FollowGroup group) {
        var heading = new Gtk.Box (HORIZONTAL, 6);
        heading.append (new Granite.HeaderLabel (group.title) { hexpand = true });
        if (group.sign_in != "") {
            var button = new Gtk.Button.with_label (_("Sign In"));
            button.clicked.connect (() => sign_in_requested (group));
            var note = new Gtk.Label (group.sign_in);
            note.add_css_class (Granite.CssClass.DIM);
            heading.append (note);
            heading.append (button);
        }

        var box = new Gtk.ListBox () {
            selection_mode = NONE
        };
        box.add_css_class (Granite.CssClass.CARD);
        for (var i = 0; i < group.rows.length; i++) {
            box.append (row (group.rows[i]));
        }

        var wrapper = new Gtk.Box (VERTICAL, 3);
        wrapper.append (heading);
        wrapper.append (box);
        list.append (wrapper);
    }

    private Gtk.Widget row (Followable item) {
        var title = new Gtk.Label (item.title) {
            xalign = 0,
            ellipsize = END
        };
        var words = new Gtk.Box (VERTICAL, 0) {
            hexpand = true,
            valign = CENTER
        };
        words.append (title);

        if (item.checkout != "") {
            var path = new Gtk.Label (
                item.checkout_missing ? _("%s (missing)").printf (item.checkout) : item.checkout
            ) {
                xalign = 0,
                ellipsize = MIDDLE
            };
            path.add_css_class (Granite.CssClass.SMALL);
            path.add_css_class (item.checkout_missing ? Granite.CssClass.ERROR : Granite.CssClass.DIM);
            words.append (path);
        }

        var box = new Gtk.Box (HORIZONTAL, 6) {
            margin_start = 9 + 18 * item.depth,
            margin_end = 9,
            margin_top = 6,
            margin_bottom = 6
        };
        box.append (words);

        if (item.accounts.length > 1) {
            var drop = new Gtk.DropDown.from_strings (item.accounts) {
                selected = item.account,
                valign = CENTER,
                tooltip_text = _("Account used for this organization")
            };
            drop.notify["selected"].connect (() => account_chosen (item, (int) drop.selected));
            box.append (drop);
        }

        if (can_review) {
            var instructions = new Gtk.Button.from_icon_name ("document-edit-symbolic") {
                tooltip_text = _("Review instructions"),
                valign = CENTER
            };
            instructions.add_css_class (Granite.STYLE_CLASS_FLAT);
            instructions.clicked.connect (() => instructions_requested (item));
            box.append (instructions);
        }

        if (item.repository) {
            box.append (checkout_menu (item));
        }

        var toggle = new Gtk.Switch () {
            active = item.following,
            valign = CENTER
        };
        toggle.update_property (Gtk.AccessibleProperty.LABEL, _("Follow %s").printf (item.title), -1);
        toggle.notify["active"].connect (() => follow_changed (item, toggle.active));
        box.append (toggle);

        return box;
    }

    private Gtk.Widget checkout_menu (Followable item) {
        var popover = new Gtk.Popover ();
        var choices = new Gtk.Box (VERTICAL, 0);

        add_choice (choices, popover, _("Choose Folder…"), () => choose_folder_requested (item));
        add_choice (choices, popover, _("Check Out…"), () => check_out_requested (item));
        if (item.checkout != "") {
            add_choice (choices, popover, _("Open Folder"), () => open_folder_requested (item));
            add_choice (choices, popover, _("Forget Folder"), () => forget_folder_requested (item));
        }

        popover.child = choices;
        return new Gtk.MenuButton () {
            icon_name = "folder-symbolic",
            popover = popover,
            tooltip_text = _("Checkout"),
            valign = CENTER
        };
    }

    private delegate void Chosen ();

    private void add_choice (Gtk.Box box, Gtk.Popover popover, string label, owned Chosen chosen) {
        var button = new Gtk.Button.with_label (label);
        button.add_css_class (Granite.STYLE_CLASS_FLAT);
        ((Gtk.Label) button.child).xalign = 0;
        button.clicked.connect (() => {
            popover.popdown ();
            chosen ();
        });
        box.append (button);
    }
}
