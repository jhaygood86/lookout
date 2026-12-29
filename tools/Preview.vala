/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* Draws the real widgets with made-up data and saves them as pictures: LOOKOUT_SHOTS=DIR lookout-preview */
namespace Lookout.Preview {
    private Item item (string title, string subtitle, ItemState state, string repo = "") {
        return new Item () { title = title, subtitle = subtitle, state = state, repo = repo };
    }

    private Snapshot github () {
        var s = new Snapshot (Service.GITHUB) { status = Status.READY };
        s.add (Section.ATTENTION, item ("Review: add font fallback", "octo/pdfkit #212 · 2 h", ItemState.REVIEW, "octo/pdfkit"));
        var failed = item ("CI failed on main", "octo/vault · 1 d", ItemState.FAILURE, "octo/vault");
        failed.dismissable = true;
        s.add (Section.ATTENTION, failed);
        var note = item ("Crash on empty vault", "octo/vault · mention · 3 h", ItemState.UNREAD, "octo/vault");
        note.markable = true;
        s.add (Section.NOTIFICATIONS, note);
        s.add (Section.PULLS, item ("Port to GTK 4", "octo/pdfkit #208 · checks passed", ItemState.SUCCESS, "octo/pdfkit"));
        s.add (Section.PULLS, item ("Bump dependencies", "octo/toolbox #41 · checks running", ItemState.PENDING));
        s.add (Section.ASSIGNED, item ("Dark mode contrast", "octo/reports #17 · 4 d", ItemState.ISSUE));
        s.add (Section.RUNNING, item ("release · main", "octo/pdfkit · 2 min", ItemState.PENDING, "octo/pdfkit"));
        s.add (Section.REPOSITORIES, item ("octo/pdfkit", "4 issues · 2 pull requests · 31 stars", ItemState.NONE, "octo/pdfkit"));
        var levels = new int[280];
        for (var i = 0; i < levels.length; i++) {
            levels[i] = (i * 7 + i % 11 * 3) % 5;
        }
        s.contributions = levels;
        s.contributions_total = 742;
        return s;
    }

    private Snapshot azure () {
        var s = new Snapshot (Service.AZURE) { status = Status.READY };
        s.add (Section.ATTENTION, item ("Review: retry the sync job", "Platform/web-service !57 · 1 h", ItemState.REVIEW, "a"));
        var failed = item ("Deploy website failed", "Northwind · main · 5 h", ItemState.FAILURE, "a");
        failed.dismissable = true;
        s.add (Section.ATTENTION, failed);
        s.add (Section.PULLS, item ("Vault export format", "vault !88 · policies passed", ItemState.SUCCESS, "a"));
        s.add (Section.ASSIGNED, item ("Bug 1042: totals round wrongly", "fabrikam · Fabrikam · Active", ItemState.ISSUE));
        s.add (Section.RUNNING, item ("ci · feature/reports", "contoso · 4 min", ItemState.PENDING, "a"));
        s.add (Section.REPOSITORIES, item ("northwind-website", "1 pull request", ItemState.NONE, "a"));
        return s;
    }

    private Followable row (string key, string title, bool following, bool repository, string checkout = "", int depth = 0) {
        return new Followable () {
            key = key, title = title, following = following, repository = repository, checkout = checkout, depth = depth
        };
    }

    private GenericArray<FollowGroup> groups (Service service) {
        var groups = new GenericArray<FollowGroup> ();
        if (service == GITHUB) {
            var owners = new FollowGroup () { title = "Accounts and Organizations" };
            owners.rows.add (row ("octo", "octo", true, false));
            owners.rows.add (row ("orbylis-desktop", "orbylis-desktop", false, false));
            groups.add (owners);
            var repos = new FollowGroup () { title = "Recent Repositories" };
            repos.rows.add (row ("a", "octo/pdfkit", true, true, "~/Sources/pdfkit"));
            repos.rows.add (row ("b", "octo/vault", true, true, "~/Sources/vault"));
            repos.rows.add (row ("c", "octo/reports", false, true));
            groups.add (repos);
        } else {
            var work = new FollowGroup () { title = "you@contoso.com · Contoso" };
            var org = row ("contoso", "contoso", true, false);
            work.rows.add (org);
            work.rows.add (row ("p/orbylis-desktop-online", "orbylis-desktop-online", true, true, "~/Sources/orbylis-desktop-online", 1));
            var shared = row ("northwind", "northwind", true, false);
            shared.accounts = { "you@contoso.com", "you@example.com" };
            work.rows.add (shared);
            groups.add (work);
            var other = new FollowGroup () {
                title = "you@contoso.com · Fabrikam", sign_in = "Sign-in expired"
            };
            other.rows.add (row ("fabrikam", "fabrikam", false, false));
            groups.add (other);
        }
        return groups;
    }

    private GenericArray<Review> reviews () {
        var all = new GenericArray<Review> ();
        all.add (new Review () {
            id = "1", repo = "octo/pdfkit", number = 212, title = "Add font fallback", state = ReviewState.READY,
            verdict = Verdict.SUGGESTIONS,
            summary = "The fallback works, but a missing font now costs a disk scan on every page.\n\nBuilt it and ran the tests: 41 passed."
        });
        all.add (new Review () { repo = "octo/vault", number = 41, title = "Bump dependencies", state = ReviewState.RUNNING });
        all.add (new Review () {
            repo = "octo/reports", number = 9, title = "Export as CSV", state = ReviewState.FAILED, message = "It ran out of time."
        });
        all.add (new Review () {
            id = "2", repo = "octo/toolbox", number = 7, title = "Port to GTK 4", state = ReviewState.POSTED, choice = "comment",
            head = "one", latest_head = "two"
        });
        all.add (new Review () {
            id = "3", repo = "octo/vault", number = 38, title = "Retry the sync", state = ReviewState.POSTED, choice = "approve",
            posted_at = new DateTime.now_utc ().to_unix ()
        });
        all[0].comments.add (new Comment () {
            path = "src/fonts.c", line = 88, body = "This scans the font folders again for every page. Keep the result.",
            context = " for (i = 0; i < pages; i++) {\n+    font = find_fallback (name);\n     draw (page, font);"
        });
        all[0].comments.add (new Comment () {
            path = "src/fonts.c", line = 40, side = "LEFT", include = false,
            body = "Removing this check lets an empty name through.", context = "-    if (name == NULL || *name == 0)"
        });
        return all;
    }

    private Review again (ReviewState state) {
        var review = reviews ()[0];
        review.state = state;
        review.verdict = Verdict.CHANGES;
        review.previous = "old";
        review.blocking = true;
        review.choice = state == ReviewState.POSTED ? "request_changes" : "";
        review.earlier.add (new Earlier () {
            id = 1, path = "src/view.c", line = 40, thread = "a", done = true, resolve = true,
            body = "Check the return value."
        });
        review.earlier.add (new Earlier () {
            id = 2, path = "src/view.c", line = 88, thread = "b", done = true, resolved = true, body = "Name this."
        });
        review.earlier.add (new Earlier () {
            id = 3, path = "src/app.c", line = 12, thread = "c", body = "Disconnect the handler.",
            note = "It is still never disconnected."
        });
        return review;
    }

    private void link (Snapshot snapshot) {
        foreach (var section in new Section[] { Section.ATTENTION, Section.PULLS }) {
            foreach (unowned var item in snapshot.items (section).data) {
                if (item.title.has_prefix ("Review:") || section == Section.PULLS) {
                    item.url = snapshot.service == Service.GITHUB
                        ? "https://github.com/octo/pdfkit/pull/212"
                        : "https://dev.azure.com/contoso/Platform/_git/web-service/pullrequest/57";
                }
            }
        }
    }

    private Gtk.Widget popover (Snapshot snapshot) {
        link (snapshot);
        var view = new PopoverView (snapshot.service, (repo) => repo != "");
        if (snapshot.service == Service.GITHUB) {
            view.show_reviews (reviews (), true);
        } else {
            view.show_reviews (new GenericArray<Review> (), true);
        }
        view.show_snapshot (snapshot);
        return view;
    }

    private Gtk.Widget following (Service service) {
        var view = new FollowingView (service) {
            width_request = 520,
            height_request = 520
        };
        view.can_review = true;
        view.show_groups (groups (service));
        return view;
    }

    private AgentTasks.Agent[] agents () {
        return {
            new AgentTasks.Agent () { id = "claude", name = "Claude Code", runs_tasks = true, is_default = true },
            new AgentTasks.Agent () { id = "codex", name = "Codex", runs_tasks = true }
        };
    }

    private Gtk.Widget icons () {
        var box = new Gtk.Box (HORIZONTAL, 24) {
            margin_start = margin_end = margin_top = margin_bottom = 24,
            halign = START,
            valign = START
        };
        var data = Environment.get_variable ("LOOKOUT_ICONS") ?? "data/icons";
        foreach (var size in new int[] { 128, 64, 48, 32, 24, 16 }) {
            var image = new Gtk.Image.from_file (Path.build_filename (data, "%d.svg".printf (size))) {
                pixel_size = size,
                valign = END
            };
            box.append (image);
        }
        foreach (unowned var name in new string[] { "github", "azure" }) {
            var file = File.new_for_path (Path.build_filename (data, "symbolic", "lookout-%s-symbolic.svg".printf (name)));
            box.append (new Gtk.Image.from_gicon (new FileIcon (file)) { pixel_size = 16, valign = END });
        }
        box.append (new Gtk.Image.from_icon_name ("ai-ask-symbolic") { valign = END });
        return box;
    }

    /* The app's window as it is, its GitHub tab fed by a stand-in for gh */
    private Gtk.Window app_window (Service shown, bool on_reviews = false) {
        var work = "";
        try {
            work = DirUtils.make_tmp ("lookout-preview-XXXXXX");
            var gh = Path.build_filename (work, "gh");
            FileUtils.set_contents (gh, """#!/bin/sh
case "$*" in
  *organizations*) echo '{"data":{"viewer":{"login":"octo","organizations":{"nodes":[{"login":"orbylis-desktop"}]},"repositories":{"nodes":[{"nameWithOwner":"octo/pdfkit"},{"nameWithOwner":"octo/vault"},{"nameWithOwner":"octo/reports"}]}}}}' ;;
esac
""");
            FileUtils.chmod (gh, 0755);
            FileUtils.set_contents (Path.build_filename (work, "gh.version"), "1.0.0");
        } catch (FileError e) {
            error ("%s", e.message);
        }
        var following = new Store (Path.build_filename (work, "following.json"));
        following.set_following (GITHUB, "octo", true);
        following.set_following (GITHUB, "octo/pdfkit", true);
        var session = new Soup.Session ();
        var az = new AzTool (work, session);
        var login = new AzureLogin (work, work, "false", "none");
        var stack = new Gtk.Stack ();
        ServicePage[] pages = {
            new GitHubPage (following, new GhTool (work, session), new Store (Path.build_filename (work, "state.json"))),
            new AzurePage (following, az, login, new AzureDevOps (login, session, following, following))
        };
        foreach (var page in pages) {
            stack.add_titled (page, page.service.to_key (), page.service.title ());
        }
        var list = new ReviewList ();
        list.show_reviews (reviews ());
        stack.add_titled (list, "reviews", "Reviews");
        foreach (var page in pages) {
            page.set_agents (agents ());
        }
        stack.visible_child_name = shown.to_key ();
        var window = new Gtk.Window () {
            title = "Lookout",
            default_width = 560,
            default_height = 640
        };
        FlatWindow.fill (window, stack);
        ((ServicePage) stack.visible_child).show_first ();
        if (on_reviews) {
            stack.visible_child = list;
        }
        return window;
    }

    /* Stands in for the agent service's answer; the sheet or the editor asks as it would of the real one */
    private void offer_models (ModelDrop drop, SendSheet? sheet) {
        drop.wanted.connect ((agent) => drop.set_models (agent, {
            new AgentTasks.Model () { id = "cloud:opus", name = "Opus", group = "cloud" },
            new AgentTasks.Model () { id = "local:small", name = "Qwen4 35B", group = "local" }
        }, "cloud:opus"));
        if (sheet != null) {
            sheet.ask_models ();
        } else {
            drop.show_agent ("claude");
        }
    }

    private Gtk.Window dialog (Gtk.Widget content, int width, int height = -1) {
        var window = new Gtk.Window () { title = "Lookout", default_width = width, default_height = height };
        FlatWindow.cover (window, content);
        return window;
    }

    private async void capture (Gtk.Application app, string directory) {
        DirUtils.create_with_parents (directory, 0755);
        string[] names = { "popover-github", "popover-azure", "following-github", "following-azure", "icons",
                           "window-github", "window-azure",
                           "popover-graph", "send-sheet", "review-list", "review-editor", "instructions", "rereview-sheet",
                           "rereview-editor", "posted" };
        foreach (unowned var name in names) {
            Gtk.Widget? child = null;
            if (name == "popover-github") {
                child = popover (github ());
            } else if (name == "popover-graph") {
                var few = github ();
                foreach (unowned var list in few.sections) {
                    list.remove_range (0, list.length);
                }
                few.add (Section.PULLS, item ("Port to GTK 4", "octo/pdfkit #208 · checks passed", ItemState.SUCCESS));
                child = popover (few);
            } else if (name == "popover-azure") {
                child = popover (azure ());
            } else if (name == "following-github") {
                child = following (GITHUB);
            } else if (name == "following-azure") {
                child = following (AZURE);
            } else if (name == "icons") {
                child = icons ();
            }

            Gtk.Window window;
            Gtk.Popover? bubble = null;
            if (name.has_prefix ("popover-")) {
                // As the panel makes its own (PopoverManager): no arrow
                bubble = new Gtk.Popover () { child = child, autohide = false, has_arrow = false };
                bubble.add_css_class ("indicator");
                var anchor = new Gtk.Box (VERTICAL, 0) {
                    width_request = 440,
                    height_request = 1,
                    valign = START
                };
                window = new Gtk.Window () { default_width = 440, default_height = 700, child = anchor };
                bubble.set_parent (anchor);
            } else if (name.has_prefix ("window-")) {
                window = app_window (name == "window-github" ? Service.GITHUB : Service.AZURE);
            } else if (name == "review-list") {
                window = app_window (GITHUB, true);
            } else if (name == "send-sheet") {
                var level = new Instructions.Level () { text = "Run meson test, and check the font fallbacks." };
                var sheet = new SendSheet ("Review octo/pdfkit #212 with AI", "octo/pdfkit", agents (), "",
                                           "Check error handling and that new behavior has tests.", level);
                offer_models (sheet.models, sheet);
                window = dialog (sheet, 460);
            } else if (name == "review-editor") {
                var editor = new ReviewEditor (reviews ()[0], "+++ b/src/fonts.c\n@@ -40,1 +88,1 @@\n-a\n+b\n");
                window = dialog (editor, 640, 720);
            } else if (name == "rereview-sheet") {
                window = dialog (new SendSheet ("Re-Review octo/pdfkit #208", "octo/pdfkit", agents (), "",
                                                "Check error handling.", new Instructions.Level (), true), 460);
            } else if (name == "rereview-editor" || name == "posted") {
                var review = again (name == "posted" ? ReviewState.POSTED : ReviewState.READY);
                var editor = new ReviewEditor (review, "+++ b/src/fonts.c\n@@ -40,1 +88,1 @@\n-a\n+b\n");
                if (name == "posted") {
                    review.earlier[0].resolved = true;
                    editor.show_posted ("");
                }
                window = dialog (editor, 640, 720);
            } else if (name == "instructions") {
                var level = new Instructions.Level () { text = "Run meson test." };
                level.agent = "claude";
                var editor = new InstructionsEditor ("octo/pdfkit", "Check error handling and that new behavior has tests.",
                                                     level, agents ());
                offer_models (editor.models, null);
                window = dialog (editor, 460);
            } else {
                window = new Gtk.Window () { child = child, decorated = false, resizable = false };
            }
            app.add_window (window);
            window.present ();
            if (bubble != null) {
                bubble.popup ();
            }
            Timeout.add (1200, () => { capture.callback (); return Source.REMOVE; });
            yield;

            Gtk.Widget shot = bubble != null ? (Gtk.Widget) bubble : (Gtk.Widget) window;
            var paintable = new Gtk.WidgetPaintable (shot);
            var snapshot = new Gtk.Snapshot ();
            paintable.snapshot (snapshot, shot.get_width (), shot.get_height ());
            var node = snapshot.free_to_node ();
            var texture = ((Gtk.Native) shot).get_renderer ().render_texture (node, null);
            texture.save_to_png (Path.build_filename (directory, name + ".png"));
            if (bubble != null) {
                bubble.unparent ();
            }
            window.destroy ();
        }
        app.quit ();
    }

    public int main (string[] args) {
        var app = new Gtk.Application ("io.github.octo.lookout.Preview", NON_UNIQUE);
        app.startup.connect (() => Granite.init ());
        app.activate.connect (() => {
            app.hold ();
            capture.begin (app, Environment.get_variable ("LOOKOUT_SHOTS") ?? "shots");
        });
        return app.run (args);
    }
}
