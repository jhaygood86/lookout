/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* Carrying a review through: a private copy of the pull request, the agent's task, and posting what the person kept. */
namespace Lookout {
    public errordomain ReviewError {
        /* The pull request has commits the review did not see */
        MOVED,
        /* Posted, but a thread stayed open */
        UNRESOLVED,
        FAILED
    }

    public class Pull : Object {
        public string head = "";
        public string target = "";
        public string head_ref = "";
        public string target_ref = "";
        public string description = "";
        public string title = "";
        public string clone_url = "";
        /* Not merged or closed */
        public bool open = true;
        /* The person's own, where the service says */
        public bool own = false;
    }

    /* A thread of comments on a pull request, as the service has it */
    public class Discussion : Object {
        public string id = "";
        /* "" for one on no line */
        public string path = "";
        /* What it began with */
        public string body = "";
        /* GitHub's number for the review it came with */
        public string review_id = "";
        /* Begun by the person */
        public bool mine = false;
        public bool resolved = false;
        public string replies = "";
    }

    /* What differs between the services */
    public interface Host : Object {
        public abstract async Pull pull (string repo, int64 number) throws Error;
        /* Sets up @git to fetch from the service; the credential goes to that program only */
        public abstract async void authorize (Command git, string repo) throws Error;
        /* Posts what is included and not yet posted, marking each as it goes, and takes the side @choice says */
        public abstract async void post (Review review, Choice choice) throws Error;
        public abstract async Discussion[] threads (string repo, int64 number) throws Error;
        public abstract async void resolve (string repo, int64 number, string thread) throws Error;
    }

    public class Reviewer : Object {
        public const string RESULT = "review.json";
        private const string PREFIX = "lookout-review-";

        public Reviews reviews { get; construct; }
        public AgentTasks tasks { get; construct; }
        public string git { get; construct; }
        /* Where private copies go: on disk, not in memory */
        public string scratch { get; construct; }

        public signal void finished (Review review);

        private HashTable<string, Host> hosts = new HashTable<string, Host> (str_hash, str_equal);
        private GenericSet<string> collecting = new GenericSet<string> (str_hash, str_equal);

        public Reviewer (Reviews reviews, AgentTasks tasks, string git, string scratch) {
            Object (reviews: reviews, tasks: tasks, git: git, scratch: scratch);
        }

        construct {
            tasks.changed.connect ((task, state, message) => {
                foreach (unowned var review in reviews.all.data) {
                    if (review.task == task && review.state == RUNNING) {
                        advance.begin (review, state, message);
                    }
                }
            });
        }

        public void set_host (Service service, Host host) {
            hosts[service.to_key ()] = host;
        }

        public bool busy () {
            foreach (unowned var review in reviews.all.data) {
                if (review.state.working ()) {
                    return true;
                }
            }
            return false;
        }

        private string folder (Review review) {
            return Path.build_filename (scratch, PREFIX + review.id);
        }

        private string diff_file (Review review) {
            return Path.build_filename (Path.get_dirname (reviews.path), "diffs", review.id);
        }

        /* The changes a finished review was about, or "" */
        public string diff (Review review) {
            try {
                string text;
                FileUtils.get_contents (diff_file (review), out text);
                return text;
            } catch (FileError e) {
                return "";
            }
        }

        private void keep_diff (Review review, string text) throws Error {
            DirUtils.create_with_parents (Path.get_dirname (diff_file (review)), 0700);
            FileUtils.set_contents (diff_file (review), text);
        }

        private void fail (Review review, string message) {
            review.state = FAILED;
            review.message = message;
            review.task = "";
            Tool.remove_tree (folder (review));
            reviews.save ();
            finished (review);
        }

        private async string run_git (Command command, string directory, string[] arguments) throws Error {
            string[] argv = {
                git, "-C", directory, "-c", "core.hooksPath=/dev/null", "-c", "core.symlinks=false",
                "-c", "core.fsmonitor=false", "-c", "core.quotePath=false", "-c", "protocol.ext.allow=never"
            };
            foreach (unowned var argument in arguments) {
                argv += argument;
            }
            return yield command.run (argv);
        }

        private static Command plain_git () {
            var command = new Command ();
            command.setenv ("GIT_TERMINAL_PROMPT", "0");
            // Nothing from a configuration of the person's runs on this copy
            command.setenv ("GIT_CONFIG_GLOBAL", "/dev/null");
            command.setenv ("GIT_CONFIG_NOSYSTEM", "1");
            return command;
        }

        /* Files an agent takes its orders from. These come from the branch being merged into, never from the pull
         * request. */
        public static bool steers_agent (string path) {
            return /(^|\/)(CLAUDE(\.local)?\.md|AGENTS(\.override)?\.md|GEMINI\.md|\.mcp\.json)$/i.match (path)
                || /(^|\/)\.(claude|codex|agents|gemini)(\/|$)/i.match (path);
        }

        /* The files git listed that steer an agent */
        private static string[] steering (string listing) throws Error {
            string[] found = {};
            foreach (unowned var path in listing.split ("\n")) {
                // git still quotes a name with a control character or a quote in it; such a one is not guessed at
                if (path.has_prefix ("\"")) {
                    if (steers_agent (path.substring (1, path.length - 2))) {
                        throw new ReviewError.FAILED (_("An agent instruction file has an unusual name"));
                    }
                } else if (path != "" && steers_agent (path)) {
                    found += path;
                }
            }
            return found;
        }

        /* Puts the pull request's files in @directory, with the diff beside them, and returns the diff. Links are
         * checked out as plain files, so nothing written here can land elsewhere. */
        public async string prepare (string directory, Pull pull, Command fetch, string? checkout,
                                     Review? before = null) throws Error {
            Tool.remove_tree (directory);
            if (DirUtils.create_with_parents (directory, 0700) != 0) {
                throw new ReviewError.FAILED (_("A private copy could not be made"));
            }
            var command = plain_git ();
            yield run_git (command, directory, { "init", "--quiet" });
            if (checkout != null) {
                try {
                    // Copies the objects there already, so that less is downloaded; the checkout is only read
                    yield run_git (command, directory,
                                   { "fetch", "--quiet", "--no-tags", "--", checkout, "+refs/heads/*:refs/checkout/*" });
                } catch (Error e) {
                    debug ("%s", e.message);
                }
            }
            yield run_git (fetch, directory,
                           { "fetch", "--quiet", "--no-tags", "--", pull.clone_url, pull.head_ref, pull.target_ref });
            try {
                yield run_git (command, directory, { "checkout", "--quiet", "--detach", pull.head });
            } catch (Error e) {
                throw new ReviewError.FAILED (_("The pull request’s commit could not be fetched: %s"), e.message);
            }
            var diff = yield run_git (command, directory,
                { "diff", "--no-color", "--no-ext-diff", "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/",
                  "%s...%s".printf (pull.target, pull.head) });

            foreach (unowned var path in steering (yield run_git (command, directory, { "ls-files" }))) {
                FileUtils.unlink (Path.build_filename (directory, path));
            }
            var restore = steering (yield run_git (command, directory, { "ls-tree", "-r", "--name-only", pull.target }));
            if (restore.length > 0) {
                string[] arguments = { "checkout", "--quiet", pull.target, "--" };
                foreach (unowned var path in restore) {
                    arguments += path;
                }
                yield run_git (command, directory, arguments);
            }

            var own = Path.build_filename (directory, ".lookout");
            Tool.remove_tree (own);
            DirUtils.create (own, 0700);
            FileUtils.set_contents (Path.build_filename (own, "pr.diff"), diff);
            if (before != null) {
                yield add_earlier_changes (own, directory, pull, fetch, before);
            }
            return diff;
        }

        /* What changed since @before was made or, where a forced push took its commit away, what there was then */
        private async void add_earlier_changes (string own, string directory, Pull pull, Command fetch, Review before)
                throws Error {
            var command = plain_git ();
            if (Regex.match_simple ("^[0-9a-f]{40,64}$", before.head)) {
                try {
                    try {
                        yield run_git (command, directory, { "cat-file", "-e", before.head + "^{commit}" });
                    } catch (Error e) {
                        yield run_git (fetch, directory, { "fetch", "--quiet", "--no-tags", "--", pull.clone_url, before.head });
                    }
                    var since = yield run_git (command, directory,
                        { "diff", "--no-color", "--no-ext-diff", "--no-textconv", before.head, pull.head });
                    FileUtils.set_contents (Path.build_filename (own, "since.diff"), since);
                    return;
                } catch (Error e) {
                    debug ("%s", e.message);
                }
            }
            FileUtils.set_contents (Path.build_filename (own, "previous.diff"), diff (before));
        }

        private static bool same_text (string a, string b) {
            return a.replace ("\r", "").strip () == b.replace ("\r", "").strip ();
        }

        /* The thread a posted comment became */
        private static Discussion? thread_of (Discussion[] threads, Review review, string id, string path, string body) {
            foreach (unowned var thread in threads) {
                if (id != "" && thread.id == id) {
                    return thread;
                }
            }
            foreach (unowned var thread in threads) {
                if (id == "" && thread.mine && thread.path == path && same_text (thread.body, body)
                    && (review.review_id == "" || thread.review_id == "" || thread.review_id == review.review_id)) {
                    return thread;
                }
            }
            return null;
        }

        /* What the person has said on this pull request through Lookout, and how each thread of it stands */
        public static void carry_over (Review review, Review before, Discussion[] threads) {
            review.earlier = new GenericArray<Earlier> ();
            review.earlier_summary = before.summary;
            review.blocking = before.choice == Choice.CHANGES.to_key ()
                || (before.blocking && before.choice == Choice.COMMENT.to_key ());
            var taken = new GenericSet<string> (str_hash, str_equal);
            Earlier[] found = {};
            foreach (unowned var item in before.earlier.data) {
                if (!item.resolved && item.thread != "") {
                    found += new Earlier () {
                        path = item.path, line = item.line, side = item.side, body = item.body, thread = item.thread
                    };
                }
            }
            if (before.summary_thread != "") {
                found += new Earlier () { body = before.summary, thread = before.summary_thread };
            }
            var with_comments = before.choice == "" || Choice.from_key (before.choice).with_comments ();
            foreach (unowned var comment in before.comments.data) {
                if (comment.posted && with_comments) {
                    var thread = thread_of (threads, before, comment.thread, comment.path, comment.body);
                    found += new Earlier () {
                        path = comment.path, line = comment.line, side = comment.side, body = comment.body,
                        thread = thread != null ? thread.id : comment.thread
                    };
                }
            }
            foreach (var item in found) {
                if (item.thread != "" && !taken.add (item.thread)) {
                    continue;
                }
                foreach (unowned var thread in threads) {
                    if (thread.id == item.thread) {
                        item.resolved = thread.resolved;
                        item.replies = thread.replies;
                    }
                }
                item.id = (int) review.earlier.length + 1;
                review.earlier.add (item);
            }
        }

        /* Takes a new review as far as handing it to the agent. @checkout is a folder of the repository, or null. */
        public async void start (Review review, string? checkout) {
            review.id = Uuid.string_random ();
            review.created = new DateTime.now_utc ().to_unix ();
            review.state = PREPARING;
            reviews.add (review);
            try {
                var host = hosts[review.service.to_key ()];
                var pull = yield host.pull (review.repo, review.number);
                var fetch = plain_git ();
                yield host.authorize (fetch, review.repo);
                review.title = Data.clean (pull.title);
                review.head = pull.head;
                review.target = pull.target;
                review.own = pull.own;
                var before = review.previous != "" ? reviews.find (review.previous) : null;
                if (before == null) {
                    review.previous = "";
                } else {
                    carry_over (review, before, yield host.threads (review.repo, review.number));
                }
                yield prepare (folder (review), pull, fetch, checkout, before);
                // Stopped while the copy was being made
                if (reviews.find (review.id) == null || review.state != PREPARING) {
                    Tool.remove_tree (folder (review));
                    return;
                }
                review.task = yield tasks.run (
                    _("Review of %s #%lld").printf (review.repo, review.number),
                    ReviewText.prompt (review, pull.description, true), folder (review), review.agent, true,
                    review.model
                );
                review.state = RUNNING;
                reviews.save ();
                // It may have finished before there was a task to match its signal with
                yield check (review);
            } catch (Error e) {
                DBusError.strip_remote_error (e);
                fail (review, e.message);
            }
        }

        private async void check (Review review) {
            try {
                string state, message;
                yield tasks.status (review.task, out state, out message);
                yield advance (review, state, message);
            } catch (Error e) {
                fail (review, _("The review was interrupted. Start it again."));
            }
        }

        private async void advance (Review review, string state, string message) {
            if (review.state != RUNNING) {
                return;
            }
            switch (state) {
                case "denied":
                    fail (review, _("You did not allow Lookout to use the agent."));
                    break;
                case "cancelled":
                    fail (review, _("Stopped."));
                    break;
                case "failed":
                    fail (review, message);
                    break;
                case "done":
                    // The signal and a status check can both say so
                    if (!collecting.add (review.id)) {
                        return;
                    }
                    try {
                        string answer;
                        string? file;
                        yield tasks.result (review.task, RESULT, out answer, out file);
                        string diff;
                        FileUtils.get_contents (Path.build_filename (folder (review), ".lookout", "pr.diff"), out diff);
                        ReviewText.read (review, file, answer, diff);
                        keep_diff (review, diff);
                        yield tasks.remove (review.task);
                        review.task = "";
                        review.state = READY;
                        review.message = "";
                        Tool.remove_tree (folder (review));
                        reviews.save ();
                        finished (review);
                    } catch (Error e) {
                        DBusError.strip_remote_error (e);
                        fail (review, e.message);
                    }
                    collecting.remove (review.id);
                    break;
                default:
                    // While it has not finished, the message says what it is waiting for
                    if (review.message != state) {
                        review.message = state;
                        reviews.save ();
                    }
                    break;
            }
        }

        public async void cancel (Review review) {
            if (review.state == RUNNING) {
                try {
                    yield tasks.cancel (review.task);
                } catch (Error e) {
                    fail (review, _("Stopped."));
                }
            } else if (review.state == PREPARING) {
                fail (review, _("Stopped."));
            }
        }

        public void discard (Review review) {
            if (!review.state.working ()) {
                Tool.remove_tree (folder (review));
                FileUtils.unlink (diff_file (review));
                reviews.remove (review);
            }
        }

        /* After a restart: picks up the tasks still there, and clears away copies no review needs */
        public async void resume () {
            var needed = new GenericSet<string> (str_hash, str_equal);
            Review[] working = {};
            foreach (unowned var review in reviews.all.data) {
                if (review.state.working ()) {
                    working += review;
                }
            }
            foreach (var review in working) {
                if (review.state == PREPARING) {
                    fail (review, _("The review was interrupted. Start it again."));
                } else {
                    needed.add (PREFIX + review.id);
                    yield check (review);
                }
            }
            try {
                var directory = Dir.open (scratch);
                unowned string? name;
                string[] stale = {};
                while ((name = directory.read_name ()) != null) {
                    if (name.has_prefix (PREFIX) && !needed.contains (name)) {
                        stale += name;
                    }
                }
                foreach (unowned var old in stale) {
                    Tool.remove_tree (Path.build_filename (scratch, old));
                }
            } catch (FileError e) {
                debug ("%s", e.message);
            }
        }

        /* Posts what the person kept. Says so first if the pull request has moved on, unless @anyway, and then only
         * as a comment: nothing is approved that the agent did not see. */
        public async void post (Review review, Choice choice, bool anyway = false) throws Error {
            if (review.state != READY) {
                return;
            }
            var host = hosts[review.service.to_key ()];
            var now = yield host.pull (review.repo, review.number);
            var moved = now.head != review.head;
            if (moved && !anyway) {
                throw new ReviewError.MOVED (_("The pull request has new commits since this review."));
            }
            var chosen = moved ? Choice.COMMENT : choice;
            review.choice = chosen.to_key ();
            try {
                yield host.post (review, chosen);
                review.state = POSTED;
                review.message = "";
                review.posted_at = new DateTime.now_utc ().to_unix ();
                review.latest_head = now.head;
                // This one is what there is to follow up from now on
                foreach (unowned var other in reviews.all.data) {
                    if (other != review && other.state == POSTED && other.service == review.service
                        && other.repo.down () == review.repo.down () && other.number == review.number) {
                        other.ended = true;
                    }
                }
            } finally {
                reviews.save ();
            }
            yield resolve (review);
        }

        /* Resolves the threads the person ticked, once the review is there */
        public async void resolve (Review review) throws Error {
            if (review.state != POSTED) {
                return;
            }
            var host = hosts[review.service.to_key ()];
            string[] open = {};
            var why = "";
            foreach (unowned var item in review.earlier.data) {
                if (!item.resolve || item.resolved || item.thread == "") {
                    continue;
                }
                try {
                    yield host.resolve (review.repo, review.number, item.thread);
                    item.resolved = true;
                } catch (Error e) {
                    why = e.message;
                    open += item.path == "" ? _("the summary") : _("%s, line %d").printf (item.path, item.line);
                }
            }
            reviews.save ();
            if (open.length > 0) {
                throw new ReviewError.UNRESOLVED (
                    _("Posted, but these threads stayed open: %s. %s").printf (string.joinv ("; ", open), why)
                );
            }
        }
    }
}
