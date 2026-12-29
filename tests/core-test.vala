/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

using Lookout;

namespace CoreTest {
    public class Fixture : Object {
        public Test_.Folder folder = new Test_.Folder ();
        public Store store;

        public Fixture () {
            store = new Store (folder.file ("config/following.json"));
        }
    }

    void follow_covers_what_belongs_to_it () {
        var f = new Fixture ();
        f.store.set_following (GITHUB, "Octo", true);
        f.store.set_following (AZURE, "org/project", true);
        assert_true (f.store.covers (GITHUB, "octo/anything"));
        assert_false (f.store.covers (GITHUB, "octocat/anything"));
        assert_true (f.store.covers (AZURE, "Org/Project/repo"));
        assert_false (f.store.covers (AZURE, "org/other/repo"));
        f.store.set_following (GITHUB, "octo", false);
        assert_false (f.store.covers (GITHUB, "octo/anything"));
        f.folder.remove ();
    }

    void store_keeps_choices_across_loads () {
        var f = new Fixture ();
        f.store.set_following (GITHUB, "octo/repo", true);
        f.store.dismiss (GITHUB, "run:1:1");
        f.store.set_checkout (GITHUB, "octo/repo", new Checkout () { access_path = "/doc/x", real_path = "/home/x" });
        f.store.set_route ("org", new Route () { account = "a@example.com", tenant = "t" });
        f.store.set_setting ("parent", "/src");

        var again = new Store (f.store.path);
        assert_true (again.is_following (GITHUB, "octo/repo"));
        assert_true (again.is_dismissed (GITHUB, "run:1:1"));
        assert_false (again.is_dismissed (AZURE, "run:1:1"));
        assert_cmpstr (again.checkout (GITHUB, "Octo/Repo").real_path, CompareOperator.EQ, "/home/x");
        assert_cmpstr (again.route ("ORG").tenant, CompareOperator.EQ, "t");
        assert_cmpstr (again.setting ("parent"), CompareOperator.EQ, "/src");
        again.set_checkout (GITHUB, "octo/repo", null);
        f.store.reload ();
        assert_null (f.store.checkout (GITHUB, "octo/repo"));
        f.folder.remove ();
    }

    void nothing_is_new_the_first_time () {
        var f = new Fixture ();
        assert_cmpint (f.store.unseen (GITHUB, { "a", "b" }).length, CompareOperator.EQ, 0);
        var fresh = f.store.unseen (GITHUB, { "a", "c" });
        assert_cmpint (fresh.length, CompareOperator.EQ, 1);
        assert_cmpstr (fresh[0], CompareOperator.EQ, "c");
        f.folder.remove ();
    }

    void unreadable_store_is_kept_aside () {
        var folder = new Test_.Folder ();
        var path = folder.write ("following.json", "not json");
        GLib.Test.expect_message (null, LogLevelFlags.LEVEL_WARNING, "*Could not read*");
        var store = new Store (path);
        GLib.Test.assert_expected_messages ();
        assert_cmpint (store.followed (GITHUB).length, CompareOperator.EQ, 0);
        assert_cmpstr (folder.read ("following.json.unreadable"), CompareOperator.EQ, "not json");
        folder.remove ();
    }

    Run run (string series, int64 sequence, RunResult result, int64 created) {
        return new Run () {
            id = "%s:%lld".printf (series, sequence), series = series, sequence = sequence, result = result,
            created = created
        };
    }

    void later_success_resolves_a_failure () {
        var now = 1000000;
        var left = Runs.unresolved ({
            run ("a", 1, FAILED, now - 50), run ("a", 2, SUCCEEDED, now - 40),
            run ("b", 3, SUCCEEDED, now - 30), run ("b", 4, FAILED, now - 20),
            run ("c", 1, FAILED, now - 10),
            run ("d", 1, FAILED, now - Runs.FAILURE_WINDOW - 1)
        }, now);
        assert_cmpint (left.length, CompareOperator.EQ, 2);
        assert_cmpstr (left[0].series, CompareOperator.EQ, "c");
        assert_cmpstr (left[1].series, CompareOperator.EQ, "b");
    }

    void remotes_name_their_repository () {
        Service service;
        string repo;
        string[,] good = {
            { "https://github.com/octo/repo.git", "octo/repo" },
            { "git@github.com:octo/repo", "octo/repo" },
            { "ssh://git@github.com/octo/repo.git/", "octo/repo" },
            { "https://org@dev.azure.com/org/My%20Project/_git/repo", "org/My Project/repo" },
            { "git@ssh.dev.azure.com:v3/org/My%20Project/repo", "org/My Project/repo" },
            { "https://org.visualstudio.com/DefaultCollection/project/_git/repo", "org/project/repo" }
        };
        for (var i = 0; i < good.length[0]; i++) {
            assert_true (Checkouts.parse_remote (good[i, 0], out service, out repo));
            assert_cmpstr (repo, CompareOperator.EQ, good[i, 1]);
        }
        foreach (unowned var bad in new string[] { "https://example.com/a/b", "/local/path", "https://github.com/only" }) {
            assert_false (Checkouts.parse_remote (bad, out service, out repo));
        }
    }

    void remotes_are_read_from_checkouts_and_worktrees () {
        var folder = new Test_.Folder ();
        folder.write ("main/.git/config",
                      "[core]\n\turl = nope\n[remote \"origin\"]\n\turl = git@github.com:octo/repo.git\n");
        folder.write ("tree/.git", "gitdir: ../main/.git/worktrees/tree\n");
        folder.write ("main/.git/worktrees/tree/commondir", "../..\n");
        assert_cmpstr (Checkouts.remote_for (folder.file ("main"), GITHUB, "Octo/Repo"), CompareOperator.EQ,
                       "git@github.com:octo/repo.git");
        assert_cmpint (Checkouts.remotes (folder.file ("tree")).length, CompareOperator.EQ, 1);
        assert_null (Checkouts.remote_for (folder.file ("main"), GITHUB, "octo/other"));
        assert_cmpint (Checkouts.remotes (folder.path).length, CompareOperator.EQ, 0);
        folder.remove ();
    }

    async void clone_into (Test_.Folder folder, MainLoop loop) {
        var git = folder.program ("git",
            "echo \"$@\" >> " + folder.file ("log") + "\nenv | grep ^GIT_CONFIG >> " + folder.file ("env") + "\n");
        try {
            var target = yield Checkouts.clone (git, AZURE, "org/My Project/repo", folder.path, true, null, "secret-token");
            assert_cmpstr (target, CompareOperator.EQ, folder.file ("repo"));
        } catch (Error e) {
            error ("%s", e.message);
        }
        folder.write ("full/thing", "x");
        try {
            yield Checkouts.clone (git, GITHUB, "octo/full", folder.path, false, "!helper", null);
            assert_not_reached ();
        } catch (Error e) {
            assert_true (e is IOError.EXISTS);
        }
        loop.quit ();
    }

    void cloning_keeps_the_token_out_of_the_arguments () {
        var folder = new Test_.Folder ();
        var loop = new MainLoop ();
        clone_into.begin (folder, loop);
        Test_.wait (loop);
        var log = folder.read ("log");
        assert_true ("clone --quiet -- https://dev.azure.com/org/My%20Project/_git/repo" in log);
        assert_true ("remote set-url origin git@ssh.dev.azure.com:v3/org/My%20Project/repo" in log);
        assert_false ("secret-token" in log);
        assert_true ("secret-token" in folder.read ("env"));
        folder.remove ();
    }

    void agent_link_carries_clean_text () {
        var item = new Item () { title = "Fix‮ it\nnow & then", subtitle = "s", url = "https://github.com/a/b/pull/1" };
        var prompt = Agent.prompt (GITHUB, "a/b", { item });
        assert_true ("Fix it now & then" in prompt);
        assert_false ("‮" in prompt);
        var uri = Agent.uri ("/home/x/a b", "git@github.com:a/b", prompt);
        assert_true (uri.has_prefix ("orbylis-agent://ask?dir=%2Fhome%2Fx%2Fa%20b&repo="));
        assert_false ("& then" in uri);
    }

    void secrets_are_not_repeated () {
        var said = Command.redact ("failed: ghp_abcdefghijklmnopqrstuvwxyz0123 and Bearer abcdefghijklmnopqrstuvwxyz");
        assert_false ("ghp_" in said);
        assert_false ("abcdefghijklmnopqrstuvwxyz" in said);
    }

    void text_is_capped_and_times_are_said () {
        assert_cmpstr (Data.clean ("abcdef", 3), CompareOperator.EQ, "abc…");
        assert_cmpstr (Data.ago (0, 30), CompareOperator.EQ, "1 min");
        assert_cmpstr (Data.ago (0, 7200), CompareOperator.EQ, "2 h");
        assert_cmpstr (Data.ago (0, 172800), CompareOperator.EQ, "2 d");
    }

    public int main (string[] args) {
        GLib.Test.init (ref args);
        GLib.Test.add_func ("/store/covers", follow_covers_what_belongs_to_it);
        GLib.Test.add_func ("/store/loads", store_keeps_choices_across_loads);
        GLib.Test.add_func ("/store/unseen", nothing_is_new_the_first_time);
        GLib.Test.add_func ("/store/unreadable", unreadable_store_is_kept_aside);
        GLib.Test.add_func ("/runs/resolved", later_success_resolves_a_failure);
        GLib.Test.add_func ("/checkouts/remotes", remotes_name_their_repository);
        GLib.Test.add_func ("/checkouts/read", remotes_are_read_from_checkouts_and_worktrees);
        GLib.Test.add_func ("/checkouts/clone", cloning_keeps_the_token_out_of_the_arguments);
        GLib.Test.add_func ("/agent/link", agent_link_carries_clean_text);
        GLib.Test.add_func ("/command/redact", secrets_are_not_repeated);
        GLib.Test.add_func ("/data/text", text_is_capped_and_times_are_said);
        return GLib.Test.run ();
    }
}
