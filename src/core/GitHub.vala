/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* GitHub, asked through gh with the person's own login. */
public class Lookout.GitHub : Object, Lookout.Host {
    private const int REPOS_PER_OWNER = 15;
    private const int AT_ONCE = 4;
    private const string FIELDS =
        "nameWithOwner url pushedAt stargazerCount issues(states:OPEN){totalCount} pullRequests(states:OPEN){totalCount}";

    public string program { get; set; }
    private Command command = new Command ();
    private string config_folder;
    public Store following { get; construct; }
    public Store state { get; construct; }

    /* Who is signed in, known after a refresh */
    public string login { get; private set; default = ""; }

    public GitHub (string program, Store following, Store state, string? config = null) {
        Object (program: program, following: following, state: state);
        config_folder = config ?? Path.build_filename (Environment.get_home_dir (), ".config", "gh");
        command.setenv ("GH_CONFIG_DIR", config_folder);
        command.setenv ("GH_HOST", "github.com");
        command.setenv ("GH_NO_UPDATE_NOTIFIER", "1");
        command.setenv ("GH_PROMPT_DISABLED", "1");
    }

    private async Json.Node api (string[] arguments, Cancellable? cancellable) throws Error {
        string[] argv = { program, "api" };
        foreach (unowned var argument in arguments) {
            argv += argument;
        }
        return Data.parse (yield command.run (argv, null, cancellable));
    }

    public static bool valid_name (string name) {
        return Regex.match_simple ("^[A-Za-z0-9_.-]{1,100}$", name) && name != "." && name != "..";
    }

    public static bool valid_repo (string repo) {
        var parts = repo.split ("/");
        return parts.length == 2 && valid_name (parts[0]) && valid_name (parts[1]);
    }

    /* The status a failure amounts to */
    public static Status status_of (Error error) {
        var message = error.message.down ();
        if ("rate limit" in message) {
            return RATE_LIMITED;
        }
        if ("http 401" in message || "gh auth login" in message || "bad credentials" in message) {
            return SIGNED_OUT;
        }
        return ERROR;
    }

    public async Snapshot refresh (Cancellable? cancellable = null) {
        var snapshot = new Snapshot (Service.GITHUB);
        var warnings = new GenericSet<string> (str_hash, str_equal);
        var now = new DateTime.now_utc ().to_unix ();

        try {
            var dashboard = yield api ({ "graphql", "-f", "query=" + dashboard_query () }, cancellable);
            var data = Data.child (Data.object (dashboard), "data");
            login = Data.text (Data.child (data, "viewer"), "login");
            read_dashboard (snapshot, data, now);
        } catch (Error e) {
            snapshot.status = status_of (e);
            snapshot.message = snapshot.status == SIGNED_OUT
                ? _("Sign in with “gh auth login” to see GitHub.")
                : snapshot.status == RATE_LIMITED ? _("GitHub’s request limit was reached.") : e.message;
            return snapshot;
        }

        try {
            var notifications = yield api ({ "/notifications?per_page=50" }, cancellable);
            read_notifications (snapshot, Data.root_array (notifications), now);
        } catch (Error e) {
            warnings.add (_("Notifications could not be read: %s").printf (e.message));
        }

        string[] scan = {};
        try {
            scan = yield read_repositories (snapshot, now, cancellable);
        } catch (Error e) {
            warnings.add (_("Repositories could not be read: %s").printf (e.message));
        }

        yield read_runs (snapshot, scan, warnings, now, cancellable);

        var said = new StringBuilder ();
        warnings.foreach ((warning) => said.append (said.len > 0 ? "\n" + warning : warning));
        snapshot.message = said.str;
        snapshot.status = READY;
        return snapshot;
    }

    private static string dashboard_query () {
        var pull = "... on PullRequest { number title url updatedAt repository { nameWithOwner } "
            + "commits(last:1) { nodes { commit { statusCheckRollup { state } } } } }";
        var issue = "... on Issue { number title url updatedAt repository { nameWithOwner } }";
        return "query { viewer { login contributionsCollection { contributionCalendar { totalContributions "
            + "weeks { contributionDays { contributionLevel } } } } } "
            + "reviews: search(query:\"is:open is:pr review-requested:@me draft:false archived:false\", type:ISSUE, first:50) { nodes { "
            + pull + " } } "
            + "mine: search(query:\"is:open is:pr author:@me archived:false sort:updated-desc\", type:ISSUE, first:50) { nodes { "
            + pull + " } } "
            + "assigned: search(query:\"is:open is:issue assignee:@me archived:false sort:updated-desc\", type:ISSUE, first:50) { nodes { "
            + issue + " } } }";
    }

    private void read_dashboard (Snapshot snapshot, Json.Object? data, int64 now) {
        foreach (unowned var node in Data.objects (Data.array (Data.child (data, "reviews"), "nodes"))) {
            var item = pull_item (node, now);
            if (item != null) {
                item.id = "review:" + item.id;
                item.state = REVIEW;
                item.title = _("Review: %s").printf (item.title);
                snapshot.add (ATTENTION, item);
            }
        }

        foreach (unowned var node in Data.objects (Data.array (Data.child (data, "mine"), "nodes"))) {
            var item = pull_item (node, now);
            if (item == null) {
                continue;
            }
            var commits = Data.objects (Data.array (Data.child (node, "commits"), "nodes"));
            var rollup = commits.length > 0 ? Data.text (Data.child (commits[0], "commit.statusCheckRollup"), "state") : "";
            switch (rollup) {
                case "SUCCESS":
                    item.state = SUCCESS;
                    item.subtitle = _("%s · checks passed").printf (item.subtitle);
                    break;
                case "FAILURE":
                case "ERROR":
                    item.state = FAILURE;
                    item.subtitle = _("%s · checks failed").printf (item.subtitle);
                    break;
                case "":
                    item.state = NONE;
                    break;
                default:
                    item.state = PENDING;
                    item.subtitle = _("%s · checks running").printf (item.subtitle);
                    break;
            }
            item.id = "pull:" + item.id;
            snapshot.add (PULLS, item);
            if (item.state == FAILURE) {
                snapshot.add (ATTENTION, item);
            }
        }

        foreach (unowned var node in Data.objects (Data.array (Data.child (data, "assigned"), "nodes"))) {
            var item = pull_item (node, now);
            if (item != null) {
                item.id = "issue:" + item.id;
                item.state = ISSUE;
                snapshot.add (ASSIGNED, item);
            }
        }

        var calendar = Data.child (data, "viewer.contributionsCollection.contributionCalendar");
        snapshot.contributions_total = (int) Data.number (calendar, "totalContributions");
        int[] levels = {};
        const string[] NAMES = { "NONE", "FIRST_QUARTILE", "SECOND_QUARTILE", "THIRD_QUARTILE", "FOURTH_QUARTILE" };
        foreach (unowned var week in Data.objects (Data.array (calendar, "weeks"))) {
            foreach (unowned var day in Data.objects (Data.array (week, "contributionDays"))) {
                var level = Data.text (day, "contributionLevel");
                var value = 0;
                for (var i = 0; i < NAMES.length; i++) {
                    if (NAMES[i] == level) {
                        value = i;
                    }
                }
                levels += value;
            }
        }
        snapshot.contributions = levels;
    }

    /* A pull request or issue of a followed repository, or null */
    private Item? pull_item (Json.Object node, int64 now) {
        var repo = Data.text (Data.child (node, "repository"), "nameWithOwner");
        var number = Data.number (node, "number");
        if (number == 0 || !following.covers (GITHUB, repo)) {
            return null;
        }
        var updated = Data.time (Data.text (node, "updatedAt"));
        return new Item () {
            id = "%s#%lld".printf (repo, number),
            title = Data.clean (Data.text (node, "title")),
            subtitle = "%s #%lld · %s".printf (repo, number, Data.ago (updated, now)),
            url = web_url (Data.text (node, "url")),
            repo = repo,
            updated = updated
        };
    }

    /* Only ever a GitHub page: what is opened came from a server */
    public static string web_url (string url) {
        return url.has_prefix ("https://github.com/") ? url : "https://github.com/notifications";
    }

    /* The page of a notification's subject, which is given as an API address */
    public static string subject_url (string api, string repo) {
        var fallback = "https://github.com/" + repo;
        var prefix = "https://api.github.com/repos/";
        if (!api.has_prefix (prefix)) {
            return fallback;
        }
        var path = api.substring (prefix.length);
        if (Regex.match_simple ("^[^/]+/[^/]+/pulls/[0-9]+$", path)) {
            return "https://github.com/" + path.replace ("/pulls/", "/pull/");
        }
        if (Regex.match_simple ("^[^/]+/[^/]+/(issues|discussions)/[0-9]+$", path)) {
            return "https://github.com/" + path;
        }
        if (Regex.match_simple ("^[^/]+/[^/]+/commits/[0-9a-fA-F]+$", path)) {
            return "https://github.com/" + path.replace ("/commits/", "/commit/");
        }
        return fallback;
    }

    private void read_notifications (Snapshot snapshot, Json.Array array, int64 now) {
        foreach (unowned var node in Data.objects (array)) {
            var repo = Data.text (Data.child (node, "repository"), "full_name");
            var id = Data.text (node, "id");
            if (!Data.flag (node, "unread") || !valid_repo (repo) || !following.covers (GITHUB, repo)) {
                continue;
            }
            var updated = Data.time (Data.text (node, "updated_at"));
            snapshot.add (NOTIFICATIONS, new Item () {
                id = id,
                title = Data.clean (Data.text (Data.child (node, "subject"), "title")),
                subtitle = "%s · %s · %s".printf (
                    repo, Data.clean (Data.text (node, "reason"), 30).replace ("_", " "), Data.ago (updated, now)
                ),
                url = subject_url (Data.text (Data.child (node, "subject"), "url"), repo),
                repo = repo,
                state = UNREAD,
                markable = true,
                updated = updated
            });
        }
    }

    /* Shows the followed repositories and returns those whose runs to look at */
    private async string[] read_repositories (Snapshot snapshot, int64 now, Cancellable? cancellable) throws Error {
        var query = new StringBuilder ("query {");
        var n = 0;
        foreach (unowned var key in following.followed (GITHUB)) {
            if (valid_repo (key)) {
                var parts = key.split ("/");
                query.append_printf (" r%d: repository(owner:\"%s\", name:\"%s\") { %s }", n++, parts[0], parts[1], FIELDS);
            } else if (valid_name (key)) {
                query.append_printf (
                    " o%d: repositoryOwner(login:\"%s\") { repositories(first:%d, ownerAffiliations:OWNER, isArchived:false, "
                    + "orderBy:{field:PUSHED_AT, direction:DESC}) { nodes { %s } } }", n++, key, REPOS_PER_OWNER, FIELDS
                );
            }
        }
        query.append (" }");
        if (n == 0) {
            return {};
        }

        var data = Data.child (Data.object (yield api ({ "graphql", "-f", "query=" + query.str }, cancellable)), "data");
        var found = new HashTable<string, Json.Object> (str_hash, str_equal);
        if (data != null) {
            foreach (unowned var name in data.get_members ()) {
                if (name.has_prefix ("o")) {
                    foreach (unowned var node in Data.objects (Data.array (Data.child (data, name + ".repositories"), "nodes"))) {
                        found[Data.text (node, "nameWithOwner")] = node;
                    }
                } else {
                    var node = Data.child (data, name);
                    if (node != null) {
                        found[Data.text (node, "nameWithOwner")] = node;
                    }
                }
            }
        }

        var items = new GenericArray<Item> ();
        found.foreach ((repo, node) => {
            if (!valid_repo (repo)) {
                return;
            }
            items.add (new Item () {
                id = "repo:" + repo,
                title = repo,
                subtitle = _("%d issues · %d pull requests · %d stars").printf (
                    (int) Data.number (Data.child (node, "issues"), "totalCount"),
                    (int) Data.number (Data.child (node, "pullRequests"), "totalCount"),
                    (int) Data.number (node, "stargazerCount")
                ),
                url = "https://github.com/" + repo,
                repo = repo,
                updated = Data.time (Data.text (node, "pushedAt"))
            });
        });
        items.sort ((a, b) => a.updated > b.updated ? -1 : a.updated < b.updated ? 1 : 0);

        string[] scan = {};
        foreach (unowned var item in items.data) {
            snapshot.add (REPOSITORIES, item);
            scan += item.repo;
        }
        return scan;
    }

    public static Run read_run (Json.Object node, string repo) {
        var status = Data.text (node, "status");
        var conclusion = Data.text (node, "conclusion");
        var result = RunResult.OTHER;
        if (status != "completed") {
            result = RUNNING;
        } else if (conclusion == "success") {
            result = SUCCEEDED;
        } else if (conclusion == "failure" || conclusion == "timed_out" || conclusion == "startup_failure"
                   || conclusion == "action_required") {
            result = FAILED;
        }
        var branch = Data.text (node, "head_branch");
        return new Run () {
            id = "run:%lld:%lld".printf (Data.number (node, "id"), Data.number (node, "run_attempt")),
            series = "%s/%lld/%lld/%s/%s".printf (
                repo, Data.number (node, "workflow_id"), Data.number (Data.child (node, "head_repository"), "id"),
                branch, Data.text (node, "event")
            ),
            sequence = Data.number (node, "run_number"),
            result = result,
            name = Data.clean (Data.text (node, "name"), 80),
            branch = Data.clean (branch, 80),
            repo = repo,
            url = web_url (Data.text (node, "html_url")),
            created = Data.time (Data.text (node, "created_at"))
        };
    }

    private async void read_runs (Snapshot snapshot, string[] repos, GenericSet<string> warnings, int64 now,
                                  Cancellable? cancellable) {
        var runs = new GenericArray<Run> ();
        for (var start = 0; start < repos.length; start += AT_ONCE) {
            var waiting = int.min (AT_ONCE, repos.length - start);
            var left = waiting;
            for (var i = 0; i < waiting; i++) {
                read_repo_runs.begin (repos[start + i], runs, warnings, cancellable, (object, result) => {
                    read_repo_runs.end (result);
                    if (--left == 0) {
                        read_runs.callback ();
                    }
                });
            }
            yield;
        }

        Run[] all = {};
        foreach (unowned var run in runs.data) {
            all += run;
            if (run.result == RUNNING) {
                snapshot.add (RUNNING, run_item (run, now, PENDING));
            }
        }
        foreach (unowned var run in Runs.unresolved (all, now)) {
            if (!state.is_dismissed (GITHUB, run.id)) {
                var item = run_item (run, now, FAILURE);
                item.title = _("%s failed on %s").printf (run.name, run.branch);
                item.dismissable = true;
                snapshot.add (ATTENTION, item);
            }
        }
    }

    private static Item run_item (Run run, int64 now, ItemState state) {
        return new Item () {
            id = run.id,
            title = "%s · %s".printf (run.name, run.branch),
            subtitle = "%s · %s".printf (run.repo, Data.ago (run.created, now)),
            url = run.url,
            repo = run.repo,
            state = state,
            updated = run.created
        };
    }

    private async void read_repo_runs (string repo, GenericArray<Run> runs, GenericSet<string> warnings,
                                       Cancellable? cancellable) {
        try {
            var answer = yield api ({ "/repos/%s/actions/runs?per_page=50".printf (repo) }, cancellable);
            foreach (unowned var node in Data.objects (Data.array (Data.object (answer), "workflow_runs"))) {
                runs.add (read_run (node, repo));
            }
        } catch (Error e) {
            // A repository without Actions, or one this login may not read, is not news
            if (!("HTTP 404" in e.message) && !("HTTP 403" in e.message)) {
                warnings.add (_("Runs of %s could not be read: %s").printf (repo, e.message));
            }
        }
    }

    public async void mark_read (string thread, Cancellable? cancellable = null) throws Error {
        if (!Regex.match_simple ("^[0-9]+$", thread)) {
            throw new IOError.INVALID_ARGUMENT ("Not a notification");
        }
        yield command.run ({ program, "api", "--method", "PATCH", "/notifications/threads/" + thread }, null, cancellable);
    }

    private static bool valid_commit (string sha) {
        return Regex.match_simple ("^[0-9a-f]{40,64}$", sha);
    }

    public async Pull pull (string repo, int64 number) throws Error {
        if (!valid_repo (repo) || number <= 0) {
            throw new IOError.INVALID_ARGUMENT ("Not a pull request");
        }
        var answer = Data.object (yield api ({ "/repos/%s/pulls/%lld".printf (repo, number) }, null));
        var head = Data.text (Data.child (answer, "head"), "sha");
        var target = Data.text (Data.child (answer, "base"), "sha");
        var branch = Data.text (Data.child (answer, "base"), "ref");
        if (!valid_commit (head) || !valid_commit (target) || branch == "" || ":" in branch) {
            throw new IOError.INVALID_DATA (_("Unexpected answer"));
        }
        if (login == "") {
            login = Data.text (Data.object (yield api ({ "/user" }, null)), "login");
        }
        var state = Data.text (answer, "state");
        return new Pull () {
            head = head, target = target, head_ref = "refs/pull/%lld/head".printf (number),
            target_ref = "refs/heads/" + branch, description = Data.text (answer, "body"), title = Data.text (answer, "title"),
            clone_url = "https://github.com/%s.git".printf (repo),
            open = state != "closed", own = Data.text (Data.child (answer, "user"), "login") == login
        };
    }

    public async void authorize (Command git, string repo) throws Error {
        // git asks gh, which has the sign-in; the token is never in a file or an argument
        git.setenv ("GH_CONFIG_DIR", config_folder);
        git.setenv ("GIT_CONFIG_COUNT", "1");
        git.setenv ("GIT_CONFIG_KEY_0", "credential.helper");
        git.setenv ("GIT_CONFIG_VALUE_0", "!'%s' auth git-credential".printf (program.replace ("'", "'\\''")));
    }

    /* One request, so that it is all posted or none of it */
    public async void post (Review review, Choice choice) throws Error {
        var summary = review.summary;
        // GitHub wants words with a request for changes
        if (choice == CHANGES && summary.strip () == "") {
            summary = _("See the comments.");
        }
        var builder = new Json.Builder ();
        builder.begin_object ();
        builder.set_member_name ("event").add_string_value (
            choice == CHANGES ? "REQUEST_CHANGES" : choice == COMMENT ? "COMMENT" : "APPROVE"
        );
        builder.set_member_name ("commit_id").add_string_value (review.head);
        builder.set_member_name ("body").add_string_value (summary);
        builder.set_member_name ("comments").begin_array ();
        foreach (unowned var comment in review.comments.data) {
            if (!choice.with_comments () || !comment.include || comment.body.strip () == "") {
                continue;
            }
            builder.begin_object ();
            builder.set_member_name ("path").add_string_value (comment.path);
            builder.set_member_name ("line").add_int_value (comment.line);
            builder.set_member_name ("side").add_string_value (comment.side);
            builder.set_member_name ("body").add_string_value (comment.body);
            builder.end_object ();
        }
        builder.end_array ().end_object ();
        var generator = new Json.Generator () { root = builder.get_root () };
        var answer = yield command.run (
            { program, "api", "--method", "POST", "/repos/%s/pulls/%lld/reviews".printf (review.repo, review.number),
              "--input", "-" }, generator.to_data (null)
        );
        review.summary_posted = true;
        foreach (unowned var comment in review.comments.data) {
            comment.posted = choice.with_comments () && comment.include && comment.body.strip () != "";
        }
        // It is posted whatever this says, so an odd answer only costs the link
        try {
            var posted = Data.object (Data.parse (answer));
            var page = Data.text (posted, "html_url");
            if (page.has_prefix ("https://github.com/")) {
                review.posted_url = page;
            }
            var id = Data.number (posted, "id");
            review.review_id = id > 0 ? id.to_string () : "";
        } catch (Error e) {
            debug ("%s", e.message);
        }
    }

    public async Discussion[] threads (string repo, int64 number) throws Error {
        if (!valid_repo (repo) || number <= 0) {
            throw new IOError.INVALID_ARGUMENT ("Not a pull request");
        }
        var parts = repo.split ("/");
        var query = "query($owner:String!,$name:String!,$number:Int!,$after:String){"
            + "repository(owner:$owner,name:$name){pullRequest(number:$number){reviewThreads(first:100,after:$after){"
            + "pageInfo{hasNextPage endCursor} nodes{id isResolved path comments(first:30){nodes{"
            + "body viewerDidAuthor author{login} pullRequestReview{databaseId}}}}}}}}";
        Discussion[] result = {};
        var after = "";
        for (var page = 0; page < 5; page++) {
            string[] arguments = {
                "graphql", "-f", "query=" + query, "-f", "owner=" + parts[0], "-f", "name=" + parts[1],
                "-F", "number=%lld".printf (number)
            };
            if (after != "") {
                arguments += "-f";
                arguments += "after=" + after;
            }
            var answer = yield api (arguments, null);
            var list = Data.child (Data.object (answer), "data.repository.pullRequest.reviewThreads");
            foreach (unowned var node in Data.objects (Data.array (list, "nodes"))) {
                var comments = Data.objects (Data.array (Data.child (node, "comments"), "nodes"));
                if (comments.length == 0) {
                    continue;
                }
                var id = Data.number (Data.child (comments[0], "pullRequestReview"), "databaseId");
                var replies = new StringBuilder ();
                for (var i = 1; i < comments.length; i++) {
                    replies.append_printf ("%s: %s\n", Data.clean (Data.text (Data.child (comments[i], "author"), "login"), 60),
                                           Data.text (comments[i], "body"));
                }
                result += new Discussion () {
                    id = Data.text (node, "id"), path = Data.text (node, "path"), body = Data.text (comments[0], "body"),
                    review_id = id > 0 ? id.to_string () : "", mine = Data.flag (comments[0], "viewerDidAuthor"),
                    resolved = Data.flag (node, "isResolved"), replies = replies.str.strip ()
                };
            }
            var info = Data.child (list, "pageInfo");
            if (!Data.flag (info, "hasNextPage")) {
                break;
            }
            after = Data.text (info, "endCursor");
        }
        return result;
    }

    public async void resolve (string repo, int64 number, string thread) throws Error {
        yield command.run ({
            program, "api", "graphql", "-f",
            "query=mutation($id:ID!){resolveReviewThread(input:{threadId:$id}){thread{isResolved}}}", "-f", "id=" + thread
        });
    }

    /* What the Following window offers: the person, their organizations and recently pushed repositories */
    public async GenericArray<FollowGroup> candidates (Cancellable? cancellable = null) throws Error {
        var query = "query { viewer { login organizations(first:50) { nodes { login } } "
            + "repositories(first:40, affiliations:[OWNER,ORGANIZATION_MEMBER,COLLABORATOR], "
            + "ownerAffiliations:[OWNER,ORGANIZATION_MEMBER,COLLABORATOR], isArchived:false, "
            + "orderBy:{field:PUSHED_AT, direction:DESC}) { nodes { nameWithOwner } } } }";
        var viewer = Data.child (Data.object (yield api ({ "graphql", "-f", "query=" + query }, cancellable)), "data.viewer");
        login = Data.text (viewer, "login");

        var shown = new GenericSet<string> (str_hash, str_equal);
        var owners = new FollowGroup () { title = _("Accounts and Organizations") };
        add_candidate (owners, shown, login, false);
        foreach (unowned var node in Data.objects (Data.array (Data.child (viewer, "organizations"), "nodes"))) {
            add_candidate (owners, shown, Data.text (node, "login"), false);
        }

        var repos = new FollowGroup () { title = _("Recent Repositories") };
        foreach (unowned var node in Data.objects (Data.array (Data.child (viewer, "repositories"), "nodes"))) {
            add_candidate (repos, shown, Data.text (node, "nameWithOwner"), true);
        }

        // What is followed but not among those, such as someone else's repository
        var others = new FollowGroup () { title = _("Also Following") };
        foreach (unowned var key in following.followed (GITHUB)) {
            add_candidate (others, shown, key, "/" in key);
        }

        var groups = new GenericArray<FollowGroup> ();
        foreach (var group in new FollowGroup[] { owners, repos, others }) {
            if (group.rows.length > 0) {
                groups.add (group);
            }
        }
        return groups;
    }

    private void add_candidate (FollowGroup group, GenericSet<string> shown, string key, bool repository) {
        if (key == "" || !shown.add (key.down ())) {
            return;
        }
        var checkout = repository ? following.checkout (GITHUB, key) : null;
        group.rows.add (new Followable () {
            key = key,
            title = key,
            repository = repository,
            following = following.is_following (GITHUB, key),
            checkout = checkout != null ? checkout.real_path : ""
        });
    }

    /* The name as GitHub spells it, or an error when there is no such owner or repository */
    public async string find (string text, Cancellable? cancellable = null) throws Error {
        if (valid_repo (text)) {
            var answer = Data.object (yield api ({ "/repos/" + text }, cancellable));
            return Data.text (answer, "full_name");
        }
        if (valid_name (text)) {
            var answer = Data.object (yield api ({ "/users/" + text }, cancellable));
            return Data.text (answer, "login");
        }
        throw new IOError.INVALID_ARGUMENT (_("Type a name or owner/repository"));
    }
}
