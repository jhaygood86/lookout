/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* The popover and the Following list, driven as a person would. Skipped where there is no display. */
using Lookout;

namespace UiTest {
    /* Every widget under @root, @root included */
    private void each (Gtk.Widget root, GenericArray<Gtk.Widget> into) {
        into.add (root);
        for (var child = root.get_first_child (); child != null; child = child.get_next_sibling ()) {
            each (child, into);
        }
    }

    private Gtk.Button[] buttons (Gtk.Widget root, string label) {
        var all = new GenericArray<Gtk.Widget> ();
        each (root, all);
        Gtk.Button[] found = {};
        foreach (unowned var widget in all.data) {
            var button = widget as Gtk.Button;
            if (button != null && (button.tooltip_text == label || button.label == label)) {
                found += button;
            }
        }
        return found;
    }

    private bool says (Gtk.Widget root, string text) {
        var all = new GenericArray<Gtk.Widget> ();
        each (root, all);
        foreach (unowned var widget in all.data) {
            var label = widget as Gtk.Label;
            if (label != null && label.label == text) {
                return true;
            }
        }
        return false;
    }

    void popover_offers_what_a_row_allows () {
        var view = new PopoverView (GITHUB, (repo) => repo == "a/mine");
        var snapshot = new Snapshot (GITHUB) { status = Status.READY };
        for (var i = 0; i < 7; i++) {
            snapshot.add (Section.ATTENTION, new Item () {
                id = "run:%d".printf (i), title = "Failed %d".printf (i), repo = i == 0 ? "a/mine" : "a/other",
                state = FAILURE, dismissable = true
            });
        }
        snapshot.add (Section.NOTIFICATIONS, new Item () { id = "1", title = "Note", markable = true });
        view.show_snapshot (snapshot);

        assert_cmpint (buttons (view, "Ask Agent").length, CompareOperator.EQ, 1);
        assert_cmpint (buttons (view, "Dismiss").length, CompareOperator.EQ, 5);
        assert_false (says (view, "Failed 6"));

        string[] heard = {};
        view.ask_requested.connect ((item) => heard += "ask " + item.id);
        view.dismiss_requested.connect ((item) => heard += "dismiss " + item.id);
        view.mark_read_requested.connect ((item) => heard += "read " + item.id);
        view.mark_all_read_requested.connect (() => heard += "all");
        view.open_requested.connect ((item) => heard += "open " + item.id);
        view.refresh_requested.connect (() => heard += "refresh");
        view.following_requested.connect (() => heard += "following");
        buttons (view, "Ask Agent")[0].clicked ();
        buttons (view, "Dismiss")[1].clicked ();
        buttons (view, "Mark as read")[0].clicked ();
        buttons (view, "Mark All Read")[0].clicked ();
        buttons (view, "Failed 2")[0].clicked ();
        buttons (view, "Refresh")[0].clicked ();
        buttons (view, "Following…")[0].clicked ();
        assert_cmpstr (string.joinv (",", heard), CompareOperator.EQ,
                       "ask run:0,dismiss run:1,read 1,all,open run:2,refresh,following");

        buttons (view, "Show 2 More")[0].clicked ();
        assert_true (says (view, "Failed 6"));
    }

    void popover_has_one_ai_button () {
        var view = new PopoverView (GITHUB, (repo) => true);
        var snapshot = new Snapshot (GITHUB) { status = Status.READY };
        snapshot.add (Section.PULLS, new Item () {
            id = "pull", title = "Port", repo = "a/mine", url = "https://github.com/a/mine/pull/3"
        });
        view.show_reviews (new GenericArray<Review> (), true);
        view.show_snapshot (snapshot);

        var both = buttons (view, "Ask Agent or Review with AI");
        assert_cmpint (both.length, CompareOperator.EQ, 1);
        var menu = (Gtk.Revealer) buttons (view, "Review with AI")[0].get_ancestor (typeof (Gtk.Revealer));
        assert_false (menu.reveal_child);
        ((Gtk.ToggleButton) both[0]).active = true;
        assert_true (menu.reveal_child);

        string[] heard = {};
        view.ask_requested.connect ((item) => heard += "ask " + item.id);
        view.review_requested.connect ((item) => heard += "review " + item.id);
        buttons (view, "Ask Agent")[0].clicked ();
        buttons (view, "Review with AI")[0].clicked ();
        assert_cmpstr (string.joinv (",", heard), CompareOperator.EQ, "ask pull,review pull");
    }

    void popover_says_why_it_is_empty () {
        var view = new PopoverView (AZURE, (repo) => false);
        view.show_snapshot (new Snapshot (AZURE) { status = Status.SIGNED_OUT, message = "Sign in" });
        assert_true (says (view, "Sign in"));
        view.show_snapshot (new Snapshot (AZURE) { status = Status.READY });
        assert_true (says (view, "Nothing to show. Follow something to see it here."));
    }

    void following_list_reports_choices () {
        var view = new FollowingView (AZURE);
        var group = new FollowGroup () { title = "a@example.com · One", sign_in = "Sign-in needed", tenant = "t" };
        var row = new Followable () {
            key = "org/p/repo", title = "repo", repository = true, checkout = "/home/x/repo", checkout_missing = true
        };
        row.accounts = { "first", "second" };
        group.rows.add (row);
        var groups = new GenericArray<FollowGroup> ();
        groups.add (group);
        view.show_groups (groups);
        assert_true (says (view, "/home/x/repo (missing)"));

        string[] heard = {};
        view.follow_changed.connect ((r, on) => heard += "follow %s".printf (on.to_string ()));
        view.sign_in_requested.connect ((g) => heard += "sign in " + g.tenant);
        view.add_account_requested.connect (() => heard += "add");
        view.account_chosen.connect ((r, index) => heard += "account %d".printf (index));
        view.choose_folder_requested.connect (() => heard += "choose");
        view.check_out_requested.connect (() => heard += "clone");
        view.open_folder_requested.connect (() => heard += "open");
        view.forget_folder_requested.connect (() => heard += "forget");

        var all = new GenericArray<Gtk.Widget> ();
        each (view, all);
        foreach (unowned var widget in all.data) {
            if (widget is Gtk.Switch) {
                ((Gtk.Switch) widget).active = true;
            } else if (widget is Gtk.DropDown) {
                ((Gtk.DropDown) widget).selected = 1;
            }
        }
        buttons (view, "Sign In")[0].clicked ();
        buttons (view, "Add Account…")[0].clicked ();
        foreach (unowned var label in new string[] { "Choose Folder…", "Check Out…", "Open Folder", "Forget Folder" }) {
            buttons (view, label)[0].clicked ();
        }
        assert_cmpstr (string.joinv (",", heard), CompareOperator.EQ,
                       "account 1,follow true,sign in t,add,choose,clone,open,forget");

        view.show_status ("Working", true);
        assert_true (says (view, "Working"));
    }

    void send_sheet_says_what_to_tell_and_whether_to_keep_it () {
        AgentTasks.Agent[] agents = { new AgentTasks.Agent () { id = "codex", name = "Codex", runs_tasks = true } };
        var sheet = new SendSheet ("Review", "octo/repo", agents, "", "From above",
                                   new Instructions.Level () { text = "Saved", agent = "codex" });
        assert_true (says (sheet, "From above"));

        Instructions.Level? told = null;
        var kept = false;
        sheet.start_requested.connect ((agent, level, save, fresh) => {
            assert_cmpstr (agent, CompareOperator.EQ, "codex");
            told = level;
            kept = save;
        });
        buttons (sheet, "Start Review")[0].clicked ();
        assert_cmpstr (told.text, CompareOperator.EQ, "Saved");
        assert_false (told.replace);
        assert_false (kept);

        var all = new GenericArray<Gtk.Widget> ();
        each (sheet, all);
        foreach (unowned var widget in all.data) {
            var check = widget as Gtk.CheckButton;
            if (check != null && check.label == "Replace them with my own") {
                check.active = true;
            } else if (widget is Gtk.Switch) {
                ((Gtk.Switch) widget).active = true;
            } else if (widget is Gtk.TextView) {
                ((Gtk.TextView) widget).buffer.text = " Only this ";
            }
        }
        buttons (sheet, "Start Review")[0].clicked ();
        assert_cmpstr (told.text, CompareOperator.EQ, "Only this");
        assert_true (told.replace);
        assert_cmpstr (told.agent, CompareOperator.EQ, "codex");
        assert_true (kept);
    }

    void send_sheet_offers_the_agents_models () {
        AgentTasks.Agent[] agents = { new AgentTasks.Agent () { id = "codex", name = "Codex", runs_tasks = true } };
        var sheet = new SendSheet ("Review", "octo/repo", agents, "codex", "", new Instructions.Level (), false, "cloud:big");
        var asked = "";
        sheet.models.wanted.connect ((agent) => asked = agent);
        sheet.ask_models ();
        assert_cmpstr (asked, CompareOperator.EQ, "codex");
        // Until the models are known there is nothing to choose, and what was saved stands
        assert_false (sheet.models.visible);
        assert_cmpstr (sheet.models.model, CompareOperator.EQ, "cloud:big");

        sheet.models.set_models ("codex", {
            new AgentTasks.Model () { id = "cloud:big", name = "Big", group = "cloud" },
            new AgentTasks.Model () { id = "local:small", name = "Small", group = "local" }
        }, "local:small");
        assert_true (sheet.models.visible);
        var all = new GenericArray<Gtk.Widget> ();
        each (sheet.models, all);
        Gtk.DropDown? drop = null;
        foreach (unowned var widget in all.data) {
            drop = drop ?? widget as Gtk.DropDown;
        }
        assert_cmpstr (((AgentTasks.Model) drop.model.get_item (0)).name, CompareOperator.EQ, "Default (Small)");
        assert_cmpuint (drop.selected, CompareOperator.EQ, 1);
        drop.selected = 2;
        assert_cmpstr (sheet.models.model, CompareOperator.EQ, "local:small");

        // An answer for an agent that is no longer chosen is dropped
        sheet.models.show_agent ("claude");
        sheet.models.set_models ("codex", { new AgentTasks.Model () { id = "cloud:big" } }, "");
        assert_false (sheet.models.visible);
        assert_cmpstr (sheet.models.model, CompareOperator.EQ, "");
    }

    void popover_offers_a_re_review_and_the_posted_page () {
        var view = new PopoverView (Service.GITHUB, (repo) => false);
        var reviews = new GenericArray<Review> ();
        reviews.add (new Review () {
            id = "1", title = "Changed since", state = ReviewState.POSTED, choice = "comment", head = "one", latest_head = "two"
        });
        reviews.add (new Review () {
            id = "2", title = "Just approved", state = ReviewState.POSTED, choice = "approve",
            posted_at = new DateTime.now_utc ().to_unix ()
        });
        reviews.add (new Review () { id = "3", title = "Long ago", state = ReviewState.POSTED, choice = "approve", posted_at = 1 });
        view.show_reviews (reviews, true);
        view.show_snapshot (new Snapshot (Service.GITHUB) { status = Status.READY });
        assert_true (says (view, "Changed since"));
        assert_true (says (view, "Just approved"));
        assert_false (says (view, "Long ago"));
        assert_cmpint (buttons (view, "Re-Review…").length, CompareOperator.EQ, 1);
        var heard = "";
        view.rereview_requested.connect ((review) => heard = review.title);
        buttons (view, "Re-Review…")[0].clicked ();
        assert_cmpstr (heard, CompareOperator.EQ, "Changed since");
    }

    void send_sheet_asks_which_kind_of_re_review () {
        AgentTasks.Agent[] agents = { new AgentTasks.Agent () { id = "codex", name = "Codex", runs_tasks = true } };
        var sheet = new SendSheet ("Re-Review", "octo/repo", agents, "", "", new Instructions.Level (), true);
        bool[] heard = {};
        sheet.start_requested.connect ((agent, level, save, fresh) => heard += fresh);
        buttons (sheet, "Start Review")[0].clicked ();
        var all = new GenericArray<Gtk.Widget> ();
        each (sheet, all);
        foreach (unowned var widget in all.data) {
            var check = widget as Gtk.CheckButton;
            if (check != null && check.label == "Fresh review") {
                check.active = true;
            }
        }
        buttons (sheet, "Start Review")[0].clicked ();
        assert_false (heard[0]);
        assert_true (heard[1]);
    }

    public int main (string[] args) {
        if (!Gtk.init_check ()) {
            print ("1..0 # SKIP no display\n");
            return 77;
        }
        Granite.init ();
        GLib.Test.init (ref args);
        GLib.Test.add_func ("/popover/rows", popover_offers_what_a_row_allows);
        GLib.Test.add_func ("/popover/one-ai-button", popover_has_one_ai_button);
        GLib.Test.add_func ("/popover/empty", popover_says_why_it_is_empty);
        GLib.Test.add_func ("/following/choices", following_list_reports_choices);
        GLib.Test.add_func ("/review/send-sheet", send_sheet_says_what_to_tell_and_whether_to_keep_it);
        GLib.Test.add_func ("/popover/re-review", popover_offers_a_re_review_and_the_posted_page);
        GLib.Test.add_func ("/review/re-review-sheet", send_sheet_asks_which_kind_of_re_review);
        GLib.Test.add_func ("/review/send-sheet-models", send_sheet_offers_the_agents_models);
        return GLib.Test.run ();
    }
}
