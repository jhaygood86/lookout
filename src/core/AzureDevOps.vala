/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* Azure DevOps, asked directly with a token of whichever account and tenant reach each organization. */
public class Lookout.AzureDevOps : Object, Lookout.Host {
    private const string VERSION = "api-version=7.1";

    public AzureLogin login { get; construct; }
    public Soup.Session session { get; construct; }
    public Store following { get; construct; }
    public Store state { get; construct; }

    /* The three services, replaced by tests */
    public string devops { get; set; default = "https://dev.azure.com"; }
    public string profiles { get; set; default = "https://app.vssps.visualstudio.com"; }
    public string management { get; set; default = "https://management.azure.com"; }

    /* An organization and one way to reach it */
    public class Reach : Object {
        public string organization { get; set; default = ""; }
        public string account { get; set; default = ""; }
        public string tenant { get; set; default = ""; }
        public string tenant_name { get; set; default = ""; }
    }

    /* A tenant whose sign-in no longer works */
    public class Expired : Object {
        public string account { get; set; default = ""; }
        public string tenant { get; set; default = ""; }
        public string tenant_name { get; set; default = ""; }
    }

    public GenericArray<Reach> reaches = new GenericArray<Reach> ();
    public GenericArray<Expired> expired = new GenericArray<Expired> ();
    private int64 discovered = 0;

    public AzureDevOps (AzureLogin login, Soup.Session session, Store following, Store state) {
        Object (login: login, session: session, following: following, state: state);
    }

    public static bool valid_organization (string name) {
        return Regex.match_simple ("^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$", name);
    }

    private static string escape (string segment) {
        return Uri.escape_string (segment, null, false);
    }

    private async Json.Object request (string url, string token, string? body, Cancellable? cancellable,
                                       string? method = null) throws Error {
        var message = new Soup.Message (method ?? (body == null ? "GET" : "POST"), url);
        if (message == null) {
            throw new IOError.INVALID_ARGUMENT ("Not an address");
        }
        message.request_headers.append ("Authorization", "Bearer " + token);
        message.request_headers.append ("Accept", "application/json");
        // Says "401" instead of sending a page to sign in on
        message.request_headers.append ("X-TFS-FedAuthRedirect", "Suppress");
        // A token must not follow a redirect to somewhere else
        message.add_flags (Soup.MessageFlags.NO_REDIRECT);
        if (body != null) {
            message.set_request_body_from_bytes ("application/json", new Bytes (body.data));
        }
        var bytes = yield session.send_and_read_async (message, Priority.DEFAULT, cancellable);
        if (message.status_code == 429) {
            throw new IOError.BUSY (_("Azure DevOps asked to slow down"));
        }
        if (message.status_code == 401 || message.status_code == 203 || message.status_code == 302) {
            throw new IOError.PERMISSION_DENIED (_("The sign-in was not accepted"));
        }
        if (message.status_code != 200) {
            throw new IOError.FAILED (_("Azure DevOps answered %u"), message.status_code);
        }
        var object = Data.object (Data.parse ((string) GhTool.terminated (bytes)));
        if (object == null) {
            throw new IOError.INVALID_DATA (_("Unexpected answer"));
        }
        return object;
    }

    private async Json.Object[] values (string url, string token, Cancellable? cancellable) throws Error {
        var answer = yield request (url, token, null, cancellable);
        return Data.objects (Data.array (answer, "value"));
    }

    /* A token and the address of a repository "organization/project/name" */
    private async string repository (string repo, out string token) throws Error {
        var parts = repo.split ("/");
        if (parts.length != 3 || !valid_organization (parts[0])) {
            throw new IOError.INVALID_ARGUMENT ("Not a repository");
        }
        yield discover (false);
        var reach = yield route (parts[0]);
        if (reach == null) {
            throw new IOError.PERMISSION_DENIED (_("No signed-in account reaches %s.").printf (parts[0]));
        }
        token = yield login.token (reach.account, reach.tenant, "ado", null);
        return "%s/%s/%s/_apis/git/repositories/%s".printf (devops, escape (parts[0]), escape (parts[1]), escape (parts[2]));
    }

    public async Pull pull (string repo, int64 number) throws Error {
        string token;
        var at = yield repository (repo, out token);
        var answer = yield request ("%s/pullrequests/%lld?%s".printf (at, number, VERSION), token, null, null);
        var head = Data.text (Data.child (answer, "lastMergeSourceCommit"), "commitId");
        var target = Data.text (Data.child (answer, "lastMergeTargetCommit"), "commitId");
        var head_ref = Data.text (answer, "sourceRefName");
        var target_ref = Data.text (answer, "targetRefName");
        if (!Regex.match_simple ("^[0-9a-f]{40,64}$", head) || !Regex.match_simple ("^[0-9a-f]{40,64}$", target)
            || !head_ref.has_prefix ("refs/") || !target_ref.has_prefix ("refs/") || ":" in head_ref || ":" in target_ref) {
            throw new IOError.INVALID_DATA (_("Unexpected answer"));
        }
        string https, ssh;
        Checkouts.addresses (AZURE, repo, out https, out ssh);
        var state = Data.text (answer, "status");
        return new Pull () {
            head = head, target = target, head_ref = head_ref, target_ref = target_ref,
            description = Data.text (answer, "description"), title = Data.text (answer, "title"), clone_url = https,
            open = state != "completed" && state != "abandoned"
        };
    }

    public async void authorize (Command git, string repo) throws Error {
        string token;
        yield repository (repo, out token);
        git.setenv ("GIT_CONFIG_COUNT", "1");
        git.setenv ("GIT_CONFIG_KEY_0", "http.https://dev.azure.com/.extraHeader");
        git.setenv ("GIT_CONFIG_VALUE_0", "Authorization: Bearer " + token);
    }

    private static string thread (string content, Comment? comment) {
        var builder = new Json.Builder ();
        builder.begin_object ();
        builder.set_member_name ("comments").begin_array ().begin_object ();
        builder.set_member_name ("parentCommentId").add_int_value (0);
        builder.set_member_name ("content").add_string_value (content);
        builder.set_member_name ("commentType").add_int_value (1);
        builder.end_object ().end_array ();
        builder.set_member_name ("status").add_int_value (1);
        if (comment != null) {
            var side = comment.side == "LEFT" ? "leftFile" : "rightFile";
            builder.set_member_name ("threadContext").begin_object ();
            builder.set_member_name ("filePath").add_string_value ("/" + comment.path);
            foreach (unowned var end in new string[] { "Start", "End" }) {
                builder.set_member_name (side + end).begin_object ();
                builder.set_member_name ("line").add_int_value (comment.line);
                builder.set_member_name ("offset").add_int_value (1);
                builder.end_object ();
            }
            builder.end_object ();
        }
        builder.end_object ();
        var generator = new Json.Generator () { root = builder.get_root () };
        return generator.to_data (null);
    }

    private static string thread_id (Json.Object answer) {
        var id = Data.number (answer, "id");
        return id > 0 ? id.to_string () : "";
    }

    /* Azure DevOps' numbers for a vote: approved, approved with suggestions and waiting for the author */
    private static int vote_of (Choice choice) {
        return choice == APPROVE ? 10 : choice == SUGGESTIONS ? 5 : choice == CHANGES ? -5 : 0;
    }

    /* A thread for the summary and one for each line, then the vote. What got there is marked, so that trying again
     * sends only the rest. */
    public async void post (Review review, Choice choice) throws Error {
        string token;
        var repository_at = yield repository (review.repo, out token);
        var pull_at = "%s/pullRequests/%lld".printf (repository_at, review.number);
        var at = "%s/threads?%s".printf (pull_at, VERSION);
        if (!review.summary_posted && review.summary.strip () != "") {
            review.summary_thread = thread_id (yield request (at, token, thread (review.summary, null), null));
            review.summary_posted = true;
            if (review.summary_thread != "" && review.url != "") {
                review.posted_url = "%s?discussionId=%s".printf (review.url, review.summary_thread);
            }
        }
        foreach (unowned var comment in review.comments.data) {
            if (choice.with_comments () && comment.include && !comment.posted && comment.body.strip () != "") {
                comment.thread = thread_id (yield request (at, token, thread (comment.body, comment), null));
                comment.posted = true;
            }
        }
        if (choice != COMMENT && !review.voted) {
            var organization = devops + "/" + escape (review.repo.split ("/")[0]);
            var connection = yield request (organization + "/_apis/connectionData", token, null, null);
            var me = Data.text (Data.child (connection, "authenticatedUser"), "id");
            if (me == "") {
                throw new IOError.INVALID_DATA (_("Unexpected answer"));
            }
            yield request ("%s/reviewers/%s?%s".printf (pull_at, escape (me), VERSION), token,
                           "{\"vote\":%d}".printf (vote_of (choice)), null, "PUT");
            review.voted = true;
        }
    }

    public async Discussion[] threads (string repo, int64 number) throws Error {
        string token;
        var at = "%s/pullRequests/%lld/threads?%s".printf (yield repository (repo, out token), number, VERSION);
        var connection = yield request (devops + "/" + escape (repo.split ("/")[0]) + "/_apis/connectionData", token, null,
                                        null);
        var me = Data.text (Data.child (connection, "authenticatedUser"), "id");
        Discussion[] result = {};
        foreach (unowned var node in yield values (at, token, null)) {
            var comments = Data.objects (Data.array (node, "comments"));
            var id = thread_id (node);
            if (id == "" || comments.length == 0 || Data.flag (node, "isDeleted")) {
                continue;
            }
            var replies = new StringBuilder ();
            for (var i = 1; i < comments.length; i++) {
                // Not the system's own notes, such as of a vote
                if (Data.text (comments[i], "commentType") != "system") {
                    replies.append_printf ("%s: %s\n",
                        Data.clean (Data.text (Data.child (comments[i], "author"), "displayName"), 60),
                        Data.text (comments[i], "content"));
                }
            }
            var path = Data.text (Data.child (node, "threadContext"), "filePath");
            var status = Data.text (node, "status");
            result += new Discussion () {
                id = id, path = path.has_prefix ("/") ? path.substring (1) : path, body = Data.text (comments[0], "content"),
                mine = me != "" && Data.text (Data.child (comments[0], "author"), "id") == me,
                resolved = status != "" && status != "active" && status != "pending", replies = replies.str.strip ()
            };
        }
        return result;
    }

    public async void resolve (string repo, int64 number, string thread) throws Error {
        if (!Regex.match_simple ("^[0-9]+$", thread)) {
            throw new IOError.INVALID_ARGUMENT ("Not a thread");
        }
        string token;
        var at = "%s/pullRequests/%lld/threads/%s?%s".printf (
            yield repository (repo, out token), number, thread, VERSION
        );
        yield request (at, token, "{\"status\":\"fixed\"}", null, "PATCH");
    }

    /* Which organizations each account reaches, through each of its tenants */
    public async void discover (bool force = false, Cancellable? cancellable = null) throws Error {
        var now = new DateTime.now_utc ().to_unix ();
        if (!force && discovered != 0 && now - discovered < 3600) {
            return;
        }

        var found = new GenericArray<Reach> ();
        var failed = new GenericArray<Expired> ();
        foreach (var account in yield login.accounts (cancellable)) {
            Json.Object[] tenants;
            try {
                var arm = yield login.token (account.username, account.tenant, "arm", cancellable);
                tenants = yield values (management + "/tenants?api-version=2022-12-01", arm, cancellable);
            } catch (Error e) {
                failed.add (new Expired () { account = account.username, tenant = account.tenant });
                continue;
            }

            foreach (unowned var tenant in tenants) {
                var id = Data.text (tenant, "tenantId");
                var name = Data.clean (Data.text (tenant, "displayName"), 60);
                try {
                    var token = yield login.token (account.username, id, "ado", cancellable);
                    var me = yield request (profiles + "/_apis/profile/profiles/me?" + VERSION, token, null, cancellable);
                    var list = yield values (
                        "%s/_apis/accounts?memberId=%s&%s".printf (profiles, escape (Data.text (me, "id")), VERSION),
                        token, cancellable
                    );
                    foreach (unowned var entry in list) {
                        var organization = Data.text (entry, "accountName");
                        if (valid_organization (organization)) {
                            found.add (new Reach () {
                                organization = organization, account = account.username, tenant = id, tenant_name = name
                            });
                        }
                    }
                } catch (Error e) {
                    failed.add (new Expired () { account = account.username, tenant = id, tenant_name = name });
                }
            }
        }
        reaches = found;
        expired = failed;
        discovered = now;
    }

    /* Every way to reach an organization, the tenant it belongs to first */
    public async Reach[] ways (string organization, Cancellable? cancellable = null) {
        var home = "";
        var message = new Soup.Message ("HEAD", devops + "/" + escape (organization));
        if (message != null) {
            message.add_flags (Soup.MessageFlags.NO_REDIRECT);
            try {
                yield session.send_and_read_async (message, Priority.DEFAULT, cancellable);
                home = message.response_headers.get_one ("X-VSS-ResourceTenant") ?? "";
            } catch (Error e) {
                debug ("%s", e.message);
            }
        }

        Reach[] first = {};
        Reach[] rest = {};
        foreach (unowned var reach in reaches.data) {
            if (reach.organization.down () == organization.down ()) {
                if (reach.tenant == home) {
                    first += reach;
                } else {
                    rest += reach;
                }
            }
        }
        foreach (unowned var reach in rest) {
            first += reach;
        }
        return first;
    }

    /* The chosen way if it still works, else the first that does */
    public async Reach? route (string organization, Cancellable? cancellable = null) {
        var found = yield ways (organization, cancellable);
        var chosen = following.route (organization);
        if (chosen != null) {
            foreach (unowned var reach in found) {
                if (reach.account == chosen.account && reach.tenant == chosen.tenant) {
                    return reach;
                }
            }
        }
        return found.length > 0 ? found[0] : null;
    }

    private string[] followed_organizations () {
        var names = new GenericSet<string> (str_hash, str_equal);
        string[] result = {};
        foreach (unowned var key in following.followed (Service.AZURE)) {
            var name = key.split ("/")[0];
            if (valid_organization (name) && names.add (name)) {
                result += name;
            }
        }
        return result;
    }

    public async Snapshot refresh (Cancellable? cancellable = null) {
        var snapshot = new Snapshot (Service.AZURE);
        var warnings = new StringBuilder ();
        var now = new DateTime.now_utc ().to_unix ();

        try {
            yield discover (false, cancellable);
        } catch (Error e) {
            snapshot.status = ERROR;
            snapshot.message = e.message;
            return snapshot;
        }
        if (reaches.length == 0) {
            snapshot.status = SIGNED_OUT;
            snapshot.message = _("Sign in with “az login”, or add an account in Following.");
            return snapshot;
        }

        var runs = new GenericArray<Run> ();
        var limited = false;
        foreach (var organization in followed_organizations ()) {
            var reach = yield route (organization, cancellable);
            if (reach == null) {
                warnings.append (_("No signed-in account reaches %s.\n").printf (organization));
                continue;
            }
            try {
                var token = yield login.token (reach.account, reach.tenant, "ado", cancellable);
                yield read_organization (snapshot, reach.organization, token, runs, now, cancellable);
            } catch (IOError.BUSY e) {
                limited = true;
            } catch (IOError.PERMISSION_DENIED e) {
                warnings.append (_("%s: sign in again as %s in Following.\n").printf (organization, reach.account));
            } catch (Error e) {
                warnings.append (_("%s could not be read: %s\n").printf (organization, e.message));
            }
        }

        add_runs (snapshot, runs, now);
        if (limited) {
            snapshot.status = RATE_LIMITED;
            snapshot.message = _("Azure DevOps asked to slow down.");
            return snapshot;
        }
        snapshot.message = warnings.str.strip ();
        snapshot.status = READY;
        return snapshot;
    }

    private void add_runs (Snapshot snapshot, GenericArray<Run> runs, int64 now) {
        Run[] all = {};
        foreach (unowned var run in runs.data) {
            all += run;
            if (run.result == RUNNING) {
                snapshot.add (RUNNING, run_item (run, now, PENDING));
            }
        }
        foreach (unowned var run in Runs.unresolved (all, now)) {
            if (!state.is_dismissed (AZURE, run.id)) {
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

    /* Whether anything of this project is followed: all of it, or some repository of it */
    private bool wants_project (string organization, string project) {
        var prefix = (organization + "/" + project).down ();
        if (following.covers (AZURE, prefix)) {
            return true;
        }
        foreach (unowned var key in following.followed (Service.AZURE)) {
            if (key.has_prefix (prefix + "/")) {
                return true;
            }
        }
        return false;
    }

    public static Run read_run (Json.Object node, string organization, string project) {
        var status = Data.text (node, "status");
        var outcome = Data.text (node, "result");
        var result = RunResult.OTHER;
        if (status == "inProgress" || status == "notStarted" || status == "cancelling") {
            result = RUNNING;
        } else if (outcome == "succeeded") {
            result = SUCCEEDED;
        } else if (outcome == "failed" || outcome == "partiallySucceeded") {
            result = FAILED;
        }
        var id = Data.number (node, "id");
        var branch = Data.text (node, "sourceBranch");
        var repository = Data.child (node, "repository");
        return new Run () {
            id = "build:%s:%lld".printf (organization, id),
            series = "%s/%s/%lld/%s".printf (
                organization, project, Data.number (Data.child (node, "definition"), "id"), branch
            ),
            sequence = id,
            result = result,
            name = Data.clean (Data.text (Data.child (node, "definition"), "name"), 80),
            branch = Data.clean (branch.replace ("refs/heads/", ""), 80),
            repo = "%s/%s/%s".printf (organization, project, Data.text (repository, "name")),
            url = web_url (Data.text (Data.child (node, "_links.web"), "href")),
            created = Data.time (Data.text (node, "queueTime"))
        };
    }

    public static string web_url (string url) {
        return url.has_prefix ("https://dev.azure.com/") || Regex.match_simple ("^https://[a-z0-9-]+\\.visualstudio\\.com/", url)
            ? url : "https://dev.azure.com/";
    }

    private async void read_organization (Snapshot snapshot, string organization, string token,
                                          GenericArray<Run> runs, int64 now, Cancellable? cancellable) throws Error {
        var base_url = devops + "/" + escape (organization);
        var connection = yield request (base_url + "/_apis/connectionData", token, null, cancellable);
        var me = Data.text (Data.child (connection, "authenticatedUser"), "id");

        var projects = yield values (base_url + "/_apis/projects?$top=200&" + VERSION, token, cancellable);
        var repositories = new HashTable<string, string> (str_hash, str_equal);
        foreach (unowned var project in projects) {
            var name = Data.text (project, "name");
            if (!wants_project (organization, name)) {
                continue;
            }
            var at = base_url + "/" + escape (name);
            try {
                foreach (unowned var repository in yield values (at + "/_apis/git/repositories?" + VERSION, token,
                                                                 cancellable)) {
                    var full = "%s/%s/%s".printf (organization, name, Data.text (repository, "name"));
                    repositories[Data.text (repository, "id")] = full;
                }
                yield read_pulls (snapshot, at, organization, name, Data.text (project, "id"), me, token,
                                  repositories, now, cancellable);
            } catch (IOError.PERMISSION_DENIED e) {
                // An access level without code still has builds and work items
                debug ("No code of %s/%s: %s", organization, name, e.message);
            }

            try {
                var builds = yield values (
                    at + "/_apis/build/builds?$top=50&queryOrder=queueTimeDescending&" + VERSION, token, cancellable
                );
                foreach (unowned var build in builds) {
                    var run = read_run (build, organization, name);
                    if (following.covers (AZURE, run.repo)) {
                        runs.add (run);
                    }
                }
            } catch (IOError.PERMISSION_DENIED e) {
                debug ("No builds of %s/%s: %s", organization, name, e.message);
            }
        }

        yield read_work_items (snapshot, organization, token, repositories, now, cancellable);
    }

    private async void read_pulls (Snapshot snapshot, string at, string organization, string project, string project_id,
                                   string me, string token, HashTable<string, string> repositories, int64 now,
                                   Cancellable? cancellable) throws Error {
        var pulls = yield values (
            at + "/_apis/git/pullrequests?searchCriteria.status=active&$top=100&" + VERSION, token, cancellable
        );
        var counts = new HashTable<string, int> (str_hash, str_equal);
        foreach (unowned var pull in pulls) {
            var repository = Data.text (Data.child (pull, "repository"), "name");
            var repo = "%s/%s/%s".printf (organization, project, repository);
            if (!following.covers (AZURE, repo)) {
                continue;
            }
            counts[repo] = counts[repo] + 1;

            var number = Data.number (pull, "pullRequestId");
            var created = Data.time (Data.text (pull, "creationDate"));
            var item = new Item () {
                id = "pull:%s/%lld".printf (organization, number),
                title = Data.clean (Data.text (pull, "title")),
                subtitle = "%s !%lld · %s".printf (repo, number, Data.ago (created, now)),
                url = "https://dev.azure.com/%s/%s/_git/%s/pullrequest/%lld".printf (
                    escape (organization), escape (project), escape (repository), number
                ),
                repo = repo,
                updated = created
            };

            if (Data.text (Data.child (pull, "createdBy"), "id") == me) {
                item.state = yield policy_state (at, project_id, number, token, cancellable);
                if (item.state == SUCCESS) {
                    item.subtitle = _("%s · policies passed").printf (item.subtitle);
                } else if (item.state == FAILURE) {
                    item.subtitle = _("%s · policies failed").printf (item.subtitle);
                    snapshot.add (ATTENTION, item);
                } else if (item.state == PENDING) {
                    item.subtitle = _("%s · policies running").printf (item.subtitle);
                }
                snapshot.add (PULLS, item);
                continue;
            }

            foreach (unowned var reviewer in Data.objects (Data.array (pull, "reviewers"))) {
                // A vote of 0 is no answer yet
                if (Data.text (reviewer, "id") == me && Data.number (reviewer, "vote") == 0 && !Data.flag (pull, "isDraft")) {
                    item.state = REVIEW;
                    item.title = _("Review: %s").printf (item.title);
                    snapshot.add (ATTENTION, item);
                }
            }
        }

        counts.foreach ((repo, count) => {
            var parts = repo.split ("/");
            snapshot.add (REPOSITORIES, new Item () {
                id = "repo:" + repo,
                title = repo,
                subtitle = ngettext ("%d pull request", "%d pull requests", count).printf (count),
                url = "https://dev.azure.com/%s/%s/_git/%s".printf (
                    escape (parts[0]), escape (parts[1]), escape (parts[2])
                ),
                repo = repo
            });
        });
    }

    /* How the branch policies of a pull request stand: any failure, else anything pending, else passed */
    public static ItemState evaluate (Json.Object[] evaluations) {
        var state = ItemState.NONE;
        foreach (unowned var evaluation in evaluations) {
            if (!Data.flag (Data.child (evaluation, "configuration"), "isBlocking")) {
                continue;
            }
            switch (Data.text (evaluation, "status")) {
                case "rejected":
                case "broken":
                    return FAILURE;
                case "running":
                case "queued":
                    state = PENDING;
                    break;
                case "approved":
                    if (state == NONE) {
                        state = SUCCESS;
                    }
                    break;
            }
        }
        return state;
    }

    private async ItemState policy_state (string at, string project_id, int64 number, string token,
                                          Cancellable? cancellable) {
        try {
            var artifact = "vstfs:///CodeReview/CodeReviewId/%s/%lld".printf (project_id, number);
            return evaluate (yield values (
                "%s/_apis/policy/evaluations?artifactId=%s&api-version=7.1-preview.1".printf (at, escape (artifact)),
                token, cancellable
            ));
        } catch (Error e) {
            debug ("%s", e.message);
            return NONE;
        }
    }

    /* The repository a work item's linked pull request or commit is in, or "" */
    public static string linked_repository (Json.Object work_item, HashTable<string, string> repositories) {
        foreach (unowned var relation in Data.objects (Data.array (work_item, "relations"))) {
            var url = Data.text (relation, "url");
            if (!url.has_prefix ("vstfs:///Git/")) {
                continue;
            }
            // vstfs:///Git/PullRequestId/{project}%2F{repository}%2F{id}
            var parts = Uri.unescape_string (url).split ("/");
            if (parts.length >= 3) {
                var repo = repositories[parts[parts.length - 2]];
                if (repo != null) {
                    return repo;
                }
            }
        }
        return "";
    }

    private async void read_work_items (Snapshot snapshot, string organization, string token,
                                        HashTable<string, string> repositories, int64 now,
                                        Cancellable? cancellable) throws Error {
        var base_url = devops + "/" + escape (organization);
        var query = "{\"query\":\"SELECT [System.Id] FROM WorkItems WHERE [System.AssignedTo] = @Me AND "
            + "[System.State] NOT IN ('Closed','Done','Removed','Completed') ORDER BY [System.ChangedDate] DESC\"}";
        var answer = yield request (base_url + "/_apis/wit/wiql?$top=50&" + VERSION, token, query, cancellable);
        var ids = new StringBuilder ();
        foreach (unowned var entry in Data.objects (Data.array (answer, "workItems"))) {
            ids.append_printf ("%s%lld", ids.len > 0 ? "," : "", Data.number (entry, "id"));
        }
        if (ids.len == 0) {
            return;
        }

        var items = yield values (
            "%s/_apis/wit/workitems?ids=%s&$expand=relations&%s".printf (base_url, ids.str, VERSION), token, cancellable
        );
        foreach (unowned var entry in items) {
            var fields = Data.child (entry, "fields");
            var project = Data.text (fields, "System.TeamProject");
            // Field names have dots of their own, so they are read one by one
            if (!following.covers (AZURE, organization + "/" + project)) {
                continue;
            }
            var number = Data.number (entry, "id");
            var changed = Data.time (Data.text (fields, "System.ChangedDate"));
            snapshot.add (ASSIGNED, new Item () {
                id = "work:%s/%lld".printf (organization, number),
                title = "%s %lld: %s".printf (
                    Data.clean (Data.text (fields, "System.WorkItemType"), 30), number,
                    Data.clean (Data.text (fields, "System.Title"))
                ),
                subtitle = "%s/%s · %s · %s".printf (
                    organization, project, Data.clean (Data.text (fields, "System.State"), 30), Data.ago (changed, now)
                ),
                url = "https://dev.azure.com/%s/%s/_workitems/edit/%lld".printf (
                    escape (organization), escape (project), number
                ),
                repo = linked_repository (entry, repositories),
                state = ISSUE,
                updated = changed
            });
        }
    }

    /* The organizations for the Following window, grouped by account and tenant */
    public async GenericArray<FollowGroup> candidates (Cancellable? cancellable = null) throws Error {
        yield discover (false, cancellable);

        var groups = new GenericArray<FollowGroup> ();
        var by_name = new HashTable<string, FollowGroup> (str_hash, str_equal);
        var seen = new GenericSet<string> (str_hash, str_equal);
        foreach (unowned var reach in reaches.data) {
            if (!seen.add (reach.organization.down ())) {
                continue;
            }
            var chosen = yield route (reach.organization, cancellable);
            var title = "%s · %s".printf (chosen.account, chosen.tenant_name != "" ? chosen.tenant_name : chosen.tenant);
            if (!by_name.contains (title)) {
                by_name[title] = new FollowGroup () { title = title };
                groups.add (by_name[title]);
            }

            var found = yield ways (reach.organization, cancellable);
            string[] labels = {};
            var account = 0;
            for (var i = 0; i < found.length; i++) {
                labels += "%s · %s".printf (found[i].account, found[i].tenant_name);
                if (found[i] == chosen) {
                    account = i;
                }
            }
            var row = new Followable () {
                key = reach.organization,
                title = reach.organization,
                following = following.is_following (AZURE, reach.organization),
                account = account
            };
            row.accounts = labels;
            by_name[title].rows.add (row);
            yield add_projects (by_name[title], reach.organization, chosen, cancellable);
        }

        foreach (unowned var tenant in expired.data) {
            var group = new FollowGroup () {
                title = "%s · %s".printf (tenant.account, tenant.tenant_name != "" ? tenant.tenant_name : tenant.tenant),
                sign_in = _("Sign-in needed")
            };
            group.tenant = tenant.tenant;
            groups.add (group);
        }
        return groups;
    }

    /* The projects of an organization and their repositories. Some access levels see projects but not code, so the
     * projects are listed by themselves first. */
    private async void add_projects (FollowGroup group, string organization, Reach reach, Cancellable? cancellable) {
        try {
            var token = yield login.token (reach.account, reach.tenant, "ado", cancellable);
            var base_url = devops + "/" + escape (organization);
            var projects = yield values (base_url + "/_apis/projects?$top=200&" + VERSION, token, cancellable);
            Json.Object[] repositories = {};
            try {
                repositories = yield values (base_url + "/_apis/git/repositories?" + VERSION, token, cancellable);
            } catch (Error e) {
                debug ("No repositories of %s: %s", organization, e.message);
            }

            foreach (unowned var project in projects) {
                var name = Data.text (project, "name");
                var key = organization + "/" + name;
                group.rows.add (new Followable () {
                    key = key, title = name, depth = 1, following = following.is_following (AZURE, key)
                });
                foreach (unowned var repository in repositories) {
                    if (Data.text (Data.child (repository, "project"), "name") != name) {
                        continue;
                    }
                    var title = Data.text (repository, "name");
                    var repo = key + "/" + title;
                    var checkout = following.checkout (AZURE, repo);
                    group.rows.add (new Followable () {
                        key = repo,
                        title = title,
                        depth = 2,
                        repository = true,
                        following = following.is_following (AZURE, repo),
                        checkout = checkout != null ? checkout.real_path : ""
                    });
                }
            }
        } catch (Error e) {
            warning ("Could not list %s: %s", organization, e.message);
        }
    }

    /* For an organization typed by name: the ways to reach it, or an error when there are none */
    public async Reach[] find (string organization, Cancellable? cancellable = null) throws Error {
        if (!valid_organization (organization)) {
            throw new IOError.INVALID_ARGUMENT (_("Type an organization’s name"));
        }
        yield discover (false, cancellable);
        var found = yield ways (organization, cancellable);
        if (found.length == 0) {
            throw new IOError.NOT_FOUND (_("No signed-in account reaches %s"), organization);
        }
        return found;
    }
}
