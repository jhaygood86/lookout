/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

using Lookout;

namespace GitHubTest {
    private const string DASHBOARD = """{"data":{"viewer":{"login":"me","contributionsCollection":{"contributionCalendar":
        {"totalContributions":7,"weeks":[{"contributionDays":[{"contributionLevel":"NONE"},{"contributionLevel":"FOURTH_QUARTILE"}]}]}}},
        "reviews":{"nodes":[{"number":1,"title":"Please look","url":"https://github.com/octo/repo/pull/1","updatedAt":"2026-01-01T00:00:00Z","repository":{"nameWithOwner":"octo/repo"}},
                            {"number":2,"title":"Elsewhere","url":"https://github.com/x/y/pull/2","updatedAt":"2026-01-01T00:00:00Z","repository":{"nameWithOwner":"x/y"}}]},
        "mine":{"nodes":[{"number":3,"title":"Broken","url":"https://evil.example/3","updatedAt":"2026-01-01T00:00:00Z","repository":{"nameWithOwner":"octo/repo"},
                           "commits":{"nodes":[{"commit":{"statusCheckRollup":{"state":"FAILURE"}}}]}},
                         {"number":4,"title":"Fine","url":"https://github.com/octo/repo/pull/4","updatedAt":"2026-01-01T00:00:00Z","repository":{"nameWithOwner":"octo/repo"},
                           "commits":{"nodes":[{"commit":{"statusCheckRollup":{"state":"SUCCESS"}}}]}}]},
        "assigned":{"nodes":[{"number":5,"title":"Do this","url":"https://github.com/octo/repo/issues/5","updatedAt":"2026-01-01T00:00:00Z","repository":{"nameWithOwner":"octo/repo"}}]}}}""";

    private const string NOTIFICATIONS = """[{"id":"11","unread":true,"reason":"review_requested","updated_at":"2026-01-01T00:00:00Z",
        "repository":{"full_name":"octo/repo"},"subject":{"title":"A thing","url":"https://api.github.com/repos/octo/repo/pulls/1"}},
        {"id":"12","unread":true,"reason":"mention","updated_at":"2026-01-01T00:00:00Z","repository":{"full_name":"x/y"},"subject":{"title":"No","url":""}}]""";

    private const string REPOS = """{"data":{"o0":{"repositories":{"nodes":[{"nameWithOwner":"octo/repo","pushedAt":"2026-01-01T00:00:00Z",
        "stargazerCount":3,"issues":{"totalCount":1},"pullRequests":{"totalCount":2}}]}}}}""";

    private const string CANDIDATES = """{"data":{"viewer":{"login":"me","organizations":{"nodes":[{"login":"octo"}]},
        "repositories":{"nodes":[{"nameWithOwner":"octo/repo"}]}}}}""";

    public class Fixture : Object {
        public Test_.Folder folder = new Test_.Folder ();
        public Store following;
        public Store state;
        public GitHub github;

        public Fixture () {
            var now = new DateTime.now_utc ().format_iso8601 ();
            folder.write ("dashboard", DASHBOARD);
            folder.write ("notifications", NOTIFICATIONS);
            folder.write ("repos", REPOS);
            folder.write ("candidates", CANDIDATES);
            folder.write ("runs", """{"workflow_runs":[
                {"id":9,"run_attempt":1,"run_number":2,"workflow_id":1,"head_branch":"main","event":"push","status":"completed",
                 "conclusion":"failure","name":"CI","html_url":"https://github.com/octo/repo/actions/runs/9","created_at":"%s"},
                {"id":10,"run_attempt":1,"run_number":3,"workflow_id":2,"head_branch":"main","event":"push","status":"in_progress",
                 "name":"Release","html_url":"https://github.com/octo/repo/actions/runs/10","created_at":"%s"}]}""".printf (now, now));
            var gh = folder.program ("gh", """cd "$(dirname "$0")"
echo "$@" >> log
case "$*" in
  *repositoryOwner*) cat repos ;;
  *organizations*) cat candidates ;;
  *reviews:*) [ -f error ] && { cat error >&2; exit 1; }; cat dashboard ;;
  *PATCH*) exit 0 ;;
  */notifications*) cat notifications ;;
  */actions/runs*) cat runs ;;
  */users/octo*) echo '{"login":"Octo"}' ;;
  */repos/octo/repo*) echo '{"full_name":"octo/repo"}' ;;
  *) echo "HTTP 404" >&2; exit 1 ;;
esac
""");
            following = new Store (folder.file ("following.json"));
            state = new Store (folder.file ("state.json"));
            following.set_following (GITHUB, "octo", true);
            github = new GitHub (gh, following, state, folder.path);
        }

        public Snapshot refresh () {
            Snapshot? result = null;
            var loop = new MainLoop ();
            github.refresh.begin (null, (o, r) => {
                result = github.refresh.end (r);
                loop.quit ();
            });
            Test_.wait (loop);
            return result;
        }
    }

    void shows_only_what_is_followed () {
        var f = new Fixture ();
        var s = f.refresh ();
        assert_cmpint (s.status, CompareOperator.EQ, Status.READY);
        assert_cmpstr (s.message, CompareOperator.EQ, "");
        // A review request, a pull request failing its checks and a failed run
        assert_cmpint ((int) s.items (Section.ATTENTION).length, CompareOperator.EQ, 3);
        assert_cmpint ((int) s.items (Section.NOTIFICATIONS).length, CompareOperator.EQ, 1);
        assert_cmpint ((int) s.items (Section.PULLS).length, CompareOperator.EQ, 2);
        assert_cmpint ((int) s.items (Section.ASSIGNED).length, CompareOperator.EQ, 1);
        assert_cmpint ((int) s.items (Section.RUNNING).length, CompareOperator.EQ, 1);
        assert_cmpint ((int) s.items (Section.REPOSITORIES).length, CompareOperator.EQ, 1);
        assert_cmpint (s.contributions.length, CompareOperator.EQ, 2);
        assert_cmpint (s.contributions[1], CompareOperator.EQ, 4);
        assert_cmpstr (f.github.login, CompareOperator.EQ, "me");
        // Only a GitHub page is ever opened
        assert_true (s.items (Section.PULLS)[0].url.has_prefix ("https://github.com/"));
        assert_cmpstr (s.items (Section.NOTIFICATIONS)[0].url, CompareOperator.EQ, "https://github.com/octo/repo/pull/1");

        var failed = s.items (Section.ATTENTION)[s.items (Section.ATTENTION).length - 1];
        assert_true (failed.dismissable);
        f.state.dismiss (GITHUB, failed.id);
        assert_cmpint ((int) f.refresh ().items (Section.ATTENTION).length, CompareOperator.EQ, 2);
        f.folder.remove ();
    }

    void says_why_it_has_nothing () {
        var f = new Fixture ();
        f.folder.write ("error", "gh: To get started, please run: gh auth login");
        assert_cmpint (f.refresh ().status, CompareOperator.EQ, Status.SIGNED_OUT);
        f.folder.write ("error", "HTTP 403: API rate limit exceeded");
        assert_cmpint (f.refresh ().status, CompareOperator.EQ, Status.RATE_LIMITED);
        f.folder.write ("error", "something else");
        assert_cmpint (f.refresh ().status, CompareOperator.EQ, Status.ERROR);
        f.folder.remove ();
    }

    async void act (Fixture f, MainLoop loop) {
        try {
            var groups = yield f.github.candidates ();
            assert_cmpint ((int) groups.length, CompareOperator.EQ, 2);
            assert_cmpint ((int) groups[0].rows.length, CompareOperator.EQ, 2);
            assert_true (groups[0].rows[1].following);
            assert_cmpstr (yield f.github.find ("octo"), CompareOperator.EQ, "Octo");
            assert_cmpstr (yield f.github.find ("octo/repo"), CompareOperator.EQ, "octo/repo");
            yield f.github.mark_read ("11");
        } catch (Error e) {
            error ("%s", e.message);
        }
        try {
            yield f.github.mark_read ("../x");
            assert_not_reached ();
        } catch (Error e) {
            assert_true (e is IOError.INVALID_ARGUMENT);
        }
        try {
            yield f.github.find ("a b");
            assert_not_reached ();
        } catch (Error e) {
            assert_true (e is IOError.INVALID_ARGUMENT);
        }
        loop.quit ();
    }

    void offers_what_can_be_followed () {
        var f = new Fixture ();
        var loop = new MainLoop ();
        act.begin (f, loop);
        Test_.wait (loop);
        assert_true ("--method PATCH /notifications/threads/11" in f.folder.read ("log"));
        f.folder.remove ();
    }

    void notification_links () {
        assert_cmpstr (GitHub.subject_url ("https://api.github.com/repos/a/b/issues/2", "a/b"), CompareOperator.EQ,
                       "https://github.com/a/b/issues/2");
        assert_cmpstr (GitHub.subject_url ("https://api.github.com/repos/a/b/commits/abc1", "a/b"), CompareOperator.EQ,
                       "https://github.com/a/b/commit/abc1");
        assert_cmpstr (GitHub.subject_url ("https://api.github.com/repos/a/b/releases/2", "a/b"), CompareOperator.EQ,
                       "https://github.com/a/b");
    }

    public int main (string[] args) {
        GLib.Test.init (ref args);
        GLib.Test.add_func ("/github/followed", shows_only_what_is_followed);
        GLib.Test.add_func ("/github/failures", says_why_it_has_nothing);
        GLib.Test.add_func ("/github/candidates", offers_what_can_be_followed);
        GLib.Test.add_func ("/github/links", notification_links);
        return GLib.Test.run ();
    }
}
