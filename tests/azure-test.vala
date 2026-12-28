/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

using Lookout;

namespace AzureTest {
    /* Two accounts: one in two tenants, one whose sign-in has expired */
    public class FakeLogin : AzureLogin {
        public FakeLogin (string folder) {
            Object (host: folder + "/host", directory: folder + "/sign-ins", python: "false", helper: "unused");
        }

        public override async Account[] accounts (Cancellable? cancellable = null) throws Error {
            return {
                new Account () { username = "a@example.com", tenant = "t1" },
                new Account () { username = "old@example.com", tenant = "t9" }
            };
        }

        public override async string token (string account, string tenant, string resource,
                                            Cancellable? cancellable = null) throws Error {
            if (account == "old@example.com") {
                throw new IOError.FAILED ("interaction_required");
            }
            return "%s-%s".printf (tenant, resource);
        }
    }

    public class Fixture : Object {
        public Test_.Folder folder = new Test_.Folder ();
        public Test_.Web web = new Test_.Web ();
        public Store following;
        public AzureDevOps azure;

        public Fixture () {
            following = new Store (folder.file ("following.json"));
            azure = new AzureDevOps (new FakeLogin (folder.path), new Soup.Session (), following,
                                     new Store (folder.file ("state.json"))) {
                devops = web.url, profiles = web.url, management = web.url
            };
            var now = new DateTime.now_utc ().format_iso8601 ();

            web.on ("/tenants", """{"value":[{"tenantId":"t1","displayName":"One"},{"tenantId":"t2","displayName":"Two"}]}""");
            web.on ("/_apis/profile/profiles/me", """{"id":"me-profile"}""");
            web.on ("/_apis/accounts", """{"value":[{"accountName":"org"}]}""");
            var head = web.on ("/org", "");
            head.header_name = "X-VSS-ResourceTenant";
            head.header_value = "t2";
            web.on ("/org/_apis/connectionData", """{"authenticatedUser":{"id":"me"}}""");
            web.on ("/org/_apis/projects", """{"value":[{"id":"p1","name":"Proj"},{"id":"p2","name":"Other"}]}""");
            web.on ("/org/Proj/_apis/git/repositories", """{"value":[{"id":"r1","name":"repo"}]}""");
            foreach (unowned var empty in new string[] { "git/repositories", "git/pullrequests", "build/builds" }) {
                web.on ("/org/Other/_apis/" + empty, """{"value":[]}""");
            }
            web.on ("/org/_apis/git/repositories",
                    """{"value":[{"id":"r1","name":"repo","project":{"name":"Proj"}}]}""");
            web.on ("/org/Proj/_apis/git/pullrequests", """{"value":[
                {"pullRequestId":1,"title":"Mine","creationDate":"%s","createdBy":{"id":"me"},"repository":{"name":"repo"}},
                {"pullRequestId":2,"title":"Theirs","creationDate":"%s","createdBy":{"id":"x"},"repository":{"name":"repo"},
                 "reviewers":[{"id":"me","vote":0}]}]}""".printf (now, now));
            web.on ("/org/Proj/_apis/policy/evaluations",
                    """{"value":[{"status":"rejected","configuration":{"isBlocking":true}}]}""");
            web.on ("/org/Proj/_apis/build/builds", """{"value":[
                {"id":5,"status":"completed","result":"failed","sourceBranch":"refs/heads/main","queueTime":"%s",
                 "definition":{"id":1,"name":"CI"},"repository":{"name":"repo"},
                 "_links":{"web":{"href":"https://dev.azure.com/org/Proj/_build/results?buildId=5"}}},
                {"id":6,"status":"inProgress","sourceBranch":"refs/heads/main","queueTime":"%s",
                 "definition":{"id":2,"name":"Deploy"},"repository":{"name":"repo"},
                 "_links":{"web":{"href":"https://evil.example/6"}}}]}""".printf (now, now));
            web.on ("/org/_apis/wit/wiql", """{"workItems":[{"id":42}]}""");
            web.on ("/org/_apis/wit/workitems", """{"value":[{"id":42,
                "fields":{"System.TeamProject":"Proj","System.Title":"Fix it","System.WorkItemType":"Bug",
                          "System.State":"Active","System.ChangedDate":"%s"},
                "relations":[{"url":"vstfs:///Git/PullRequestId/p1%%2Fr1%%2F1"}]}]}""".printf (now));
        }

        public Snapshot refresh () {
            Snapshot? result = null;
            var loop = new MainLoop ();
            azure.refresh.begin (null, (o, r) => {
                result = azure.refresh.end (r);
                loop.quit ();
            });
            Test_.wait (loop);
            return result;
        }
    }

    void uses_the_tenant_the_organization_belongs_to () {
        var f = new Fixture ();
        f.following.set_following (AZURE, "org/Proj", true);
        var s = f.refresh ();
        assert_cmpint (s.status, CompareOperator.EQ, Status.READY);
        assert_cmpstr (s.message, CompareOperator.EQ, "");
        assert_cmpuint (f.azure.expired.length, CompareOperator.EQ, 1);
        // A review, my failing pull request and a failed run
        assert_cmpuint (s.items (Section.ATTENTION).length, CompareOperator.EQ, 3);
        assert_cmpuint (s.items (Section.PULLS).length, CompareOperator.EQ, 1);
        assert_cmpuint (s.items (Section.RUNNING).length, CompareOperator.EQ, 1);
        assert_cmpuint (s.items (Section.ASSIGNED).length, CompareOperator.EQ, 1);
        assert_cmpstr (s.items (Section.ASSIGNED)[0].repo, CompareOperator.EQ, "org/Proj/repo");
        assert_cmpuint (s.items (Section.REPOSITORIES).length, CompareOperator.EQ, 1);
        assert_cmpstr (s.items (Section.RUNNING)[0].url, CompareOperator.EQ, "https://dev.azure.com/");
        assert_true ("Bearer t2-ado" in f.web.tokens[f.web.tokens.length - 1]);
        assert_false (f.web.was_asked ("GET /org/Other"));

        // The person's choice of account wins over the organization's own tenant
        f.following.set_route ("org", new Route () { account = "a@example.com", tenant = "t1" });
        f.refresh ();
        assert_true ("Bearer t1-ado" in f.web.tokens[f.web.tokens.length - 1]);
        f.folder.remove ();
    }

    void says_what_cannot_be_reached () {
        var f = new Fixture ();
        f.following.set_following (AZURE, "elsewhere", true);
        var s = f.refresh ();
        assert_true ("elsewhere" in s.message);

        f.following.set_following (AZURE, "elsewhere", false);
        f.following.set_following (AZURE, "org", true);
        f.web.on ("/org/_apis/connectionData", "", 401);
        assert_true ("sign in again as a@example.com" in f.refresh ().message);
        f.web.on ("/org/_apis/connectionData", "", 429);
        assert_cmpint (f.refresh ().status, CompareOperator.EQ, Status.RATE_LIMITED);
        f.folder.remove ();
    }

    async void list (Fixture f, MainLoop loop) {
        try {
            var groups = yield f.azure.candidates ();
            assert_cmpuint (groups.length, CompareOperator.EQ, 2);
            assert_cmpstr (groups[0].title, CompareOperator.EQ, "a@example.com · Two");
            // The organization, both its projects and the one repository
            assert_cmpuint (groups[0].rows.length, CompareOperator.EQ, 4);
            assert_cmpint (groups[0].rows[0].accounts.length, CompareOperator.EQ, 2);
            assert_cmpstr (groups[1].tenant, CompareOperator.EQ, "t9");
            assert_cmpint ((yield f.azure.find ("org")).length, CompareOperator.EQ, 2);
        } catch (Error e) {
            error ("%s", e.message);
        }
        try {
            yield f.azure.find ("a/b");
            assert_not_reached ();
        } catch (Error e) {
            assert_true (e is IOError.INVALID_ARGUMENT);
        }
        loop.quit ();
    }

    void offers_organizations_by_account_and_tenant () {
        var f = new Fixture ();
        var loop = new MainLoop ();
        list.begin (f, loop);
        Test_.wait (loop);
        f.folder.remove ();
    }

    async void sign_ins (Test_.Folder folder, MainLoop loop) {
        folder.write ("host/azureProfile.json", "{}");
        var python = folder.program ("python",
            "case \"$3\" in accounts) echo '[{\"username\":\"a@example.com\",\"tenant\":\"t\"}]' ;; "
            + "*) echo '{\"token\":\"tok\"}' ;; esac\n");
        var az = folder.program ("az", "echo \"$AZURE_CONFIG_DIR $@\" >> " + folder.file ("log") + "\n");
        var login = new AzureLogin (folder.file ("host"), folder.file ("sign-ins"), python, "helper.py") { az = az };
        try {
            assert_cmpint ((yield login.accounts ()).length, CompareOperator.EQ, 1);
            assert_cmpstr (yield login.token ("a@example.com", "t", "ado"), CompareOperator.EQ, "tok");
            assert_cmpstr (folder.read ("sign-ins/host/azureProfile.json"), CompareOperator.EQ, "{}");
            yield login.sign_in ("t2");
        } catch (Error e) {
            error ("%s", e.message);
        }
        assert_cmpint (login.folders ().length, CompareOperator.EQ, 2);
        assert_true ("added-" in folder.read ("log"));
        assert_true ("--tenant t2" in folder.read ("log"));

        folder.program ("az", "exit 1\n");
        var before = login.folders ().length;
        try {
            yield login.sign_in (null);
            assert_not_reached ();
        } catch (Error e) {
            debug ("%s", e.message);
        }
        assert_cmpint (login.folders ().length, CompareOperator.LE, before);

        folder.program ("python", "echo '{\"error\": \"invalid_grant\"}'; exit 1\n");
        try {
            yield login.token ("a@example.com", "t", "ado");
            assert_not_reached ();
        } catch (Error e) {
            assert_cmpstr (e.message, CompareOperator.EQ, "The Azure sign-in has expired. Sign in again.");
        }
        folder.program ("python", "echo '{\"error\": \"ModuleNotFoundError\"}'; exit 1\n");
        try {
            yield login.accounts ();
            assert_not_reached ();
        } catch (Error e) {
            assert_cmpstr (e.message, CompareOperator.EQ, "The Azure sign-in could not be read (ModuleNotFoundError)");
        }
        loop.quit ();
    }

    void sign_ins_are_copies_and_their_own () {
        var folder = new Test_.Folder ();
        var loop = new MainLoop ();
        sign_ins.begin (folder, loop);
        Test_.wait (loop);
        folder.remove ();
    }

    void shows_what_an_access_level_allows () {
        var f = new Fixture ();
        f.following.set_following (AZURE, "org", true);
        f.web.on ("/org/Proj/_apis/git/repositories", "", 401);
        f.web.on ("/org/_apis/git/repositories", "", 401);
        var s = f.refresh ();
        assert_cmpstr (s.message, CompareOperator.EQ, "");
        assert_cmpuint (s.items (Section.ASSIGNED).length, CompareOperator.EQ, 1);
        assert_cmpuint (s.items (Section.RUNNING).length, CompareOperator.EQ, 1);

        var loop = new MainLoop ();
        f.azure.candidates.begin (null, (o, r) => {
            try {
                // The organization and both its projects
                assert_cmpuint (f.azure.candidates.end (r)[0].rows.length, CompareOperator.EQ, 3);
            } catch (Error e) {
                error ("%s", e.message);
            }
            loop.quit ();
        });
        Test_.wait (loop);
        f.folder.remove ();
    }

    void policies_add_up () {
        var parsed = new Json.Object[0];
        assert_cmpint (AzureDevOps.evaluate (parsed), CompareOperator.EQ, ItemState.NONE);
        foreach (unowned var pair in new string[] { "approved:2", "running:3", "rejected:4" }) {
            var parts = pair.split (":");
            var node = new Json.Object ();
            var configuration = new Json.Object ();
            configuration.set_boolean_member ("isBlocking", true);
            node.set_object_member ("configuration", configuration);
            node.set_string_member ("status", parts[0]);
            parsed += node;
        }
        assert_cmpint (AzureDevOps.evaluate (parsed), CompareOperator.EQ, ItemState.FAILURE);
        assert_cmpint (AzureDevOps.evaluate (parsed[0:2]), CompareOperator.EQ, ItemState.PENDING);
        assert_cmpint (AzureDevOps.evaluate (parsed[0:1]), CompareOperator.EQ, ItemState.SUCCESS);
    }

    public int main (string[] args) {
        GLib.Test.init (ref args);
        GLib.Test.add_func ("/azure/tenant", uses_the_tenant_the_organization_belongs_to);
        GLib.Test.add_func ("/azure/unreachable", says_what_cannot_be_reached);
        GLib.Test.add_func ("/azure/candidates", offers_organizations_by_account_and_tenant);
        GLib.Test.add_func ("/azure/sign-ins", sign_ins_are_copies_and_their_own);
        GLib.Test.add_func ("/azure/access", shows_what_an_access_level_allows);
        GLib.Test.add_func ("/azure/policies", policies_add_up);
        return GLib.Test.run ();
    }
}
