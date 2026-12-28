/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* Carrying a review through: a private copy of the pull request, the agent's task, and posting what the person kept. */
namespace Lookout {
    public errordomain ReviewError {
        /* The pull request has commits the review did not see */
        MOVED,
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
    }

    /* What differs between the services */
    public interface Host : Object {
        public abstract async Pull pull (string repo, int64 number) throws Error;
        /* Sets up @git to fetch from the service; the credential goes to that program only */
        public abstract async void authorize (Command git, string repo) throws Error;
        /* Posts what is included and not yet posted, marking each as it goes */
        public abstract async void post (Review review) throws Error;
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
        public async string prepare (string directory, Pull pull, Command fetch, string? checkout) throws Error {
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
            return diff;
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
                yield prepare (folder (review), pull, fetch, checkout);
                // Stopped while the copy was being made
                if (reviews.find (review.id) == null || review.state != PREPARING) {
                    Tool.remove_tree (folder (review));
                    return;
                }
                review.task = yield tasks.run (
                    _("Review of %s #%lld").printf (review.repo, review.number),
                    ReviewText.prompt (review, pull.description, true), folder (review), review.agent, true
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

        /* Posts what the person kept. Says so first if the pull request has moved on, unless @anyway. */
        public async void post (Review review, bool anyway = false) throws Error {
            if (review.state != READY) {
                return;
            }
            var host = hosts[review.service.to_key ()];
            if (!anyway) {
                var now = yield host.pull (review.repo, review.number);
                if (now.head != review.head) {
                    throw new ReviewError.MOVED (_("The pull request has new commits since this review."));
                }
            }
            try {
                yield host.post (review);
                review.state = POSTED;
                review.message = "";
            } finally {
                reviews.save ();
            }
        }
    }
}
