/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* Keeps one service's snapshot current: what an indicator does that is not drawing. */
public abstract class Lookout.Watcher : Object {
    private const int EVERY = 5 * 60;
    private const int AFTER_A_LIMIT = 20 * 60;
    private const int FRESH = 60;

    public Service service { get; construct; }
    public Store following { get; construct; }
    public Store state { get; construct; }

    public Snapshot snapshot { get; private set; }
    public signal void updated (Snapshot snapshot);
    /* A failure or review request that was not there before */
    public signal void news (Item item);

    /* False while the indicator is turned off, when nothing is fetched or downloaded */
    public bool active { get; set; default = true; }

    private bool busy = false;
    private bool again = false;
    private int64 refreshed = 0;
    private uint timer = 0;

    construct {
        snapshot = new Snapshot (service);
    }

    protected abstract async Snapshot fetch ();
    /* The service itself, for what is asked outside a refresh */
    public abstract Host host { get; }

    public void start () {
        following.changed.connect (() => refresh.begin ());
        refresh.begin ();
    }

    protected void publish (Snapshot next) {
        snapshot = next;
        updated (next);
    }

    public async void refresh () {
        if (!active) {
            return;
        }
        if (busy) {
            // Once more when done, as what is followed may have changed meanwhile
            again = true;
            return;
        }
        busy = true;
        do {
            again = false;
            var next = yield fetch ();
            refreshed = get_monotonic_time ();
            publish (next);
            announce (next);
        } while (again);
        busy = false;
        schedule (snapshot.status == RATE_LIMITED ? AFTER_A_LIMIT : EVERY);
    }

    /* For when the popover opens */
    public void refresh_if_old () {
        if (refreshed == 0 || get_monotonic_time () - refreshed > FRESH * TimeSpan.SECOND) {
            refresh.begin ();
        }
    }

    private void schedule (int seconds) {
        if (timer != 0) {
            Source.remove (timer);
        }
        timer = Timeout.add_seconds (seconds, () => {
            timer = 0;
            refresh.begin ();
            return Source.REMOVE;
        });
    }

    private void announce (Snapshot next) {
        if (next.status != READY) {
            return;
        }
        string[] ids = {};
        foreach (unowned var item in next.items (ATTENTION).data) {
            ids += item.id;
        }
        foreach (unowned var id in state.unseen (service, ids)) {
            foreach (unowned var item in next.items (ATTENTION).data) {
                if (item.id == id) {
                    news (item);
                }
            }
        }
    }

    /* Takes a row out without asking the service again */
    protected void remove (Section section, string id) {
        unowned var items = snapshot.items (section);
        for (var i = 0; i < items.length; i++) {
            if (items[i].id == id) {
                items.remove_index (i);
                updated (snapshot);
                return;
            }
        }
    }

    public void dismiss (Item item) {
        state.dismiss (service, item.id);
        remove (ATTENTION, item.id);
    }

    public virtual async void mark_read (Item item) throws Error {
    }

    public async void mark_all_read () throws Error {
        Item[] unread = {};
        foreach (unowned var item in snapshot.items (NOTIFICATIONS).data) {
            unread += item;
        }
        foreach (var item in unread) {
            yield mark_read (item);
        }
    }

    public bool has_checkout (string repo) {
        return following.checkout (service, repo) != null;
    }

    /* The link that asks the agent about a row, given where the checkout is now */
    public string ask_link (Item item, string directory, string access) throws Error {
        var remote = Checkouts.remote_for (access, service, item.repo);
        if (remote == null) {
            throw new IOError.NOT_FOUND (_("%s is not a checkout of %s").printf (directory, item.repo));
        }
        Item[] about = {};
        // A repository's row stands for everything waiting there
        if (item.id.has_prefix ("repo:")) {
            foreach (unowned var waiting in snapshot.items (ATTENTION).data) {
                if (waiting.repo == item.repo) {
                    about += waiting;
                }
            }
        }
        if (about.length == 0) {
            about = { item };
        }
        return Agent.uri (directory, remote, Agent.prompt (service, item.repo, about), following.setting ("ask-agent"));
    }
}

public class Lookout.GitHubWatcher : Watcher {
    public Tool tool { get; construct; }
    private GitHub client;

    public override Host host {
        get { return client; }
    }

    public GitHubWatcher (Tool tool, Store following, Store state) {
        Object (service: Service.GITHUB, tool: tool, following: following, state: state);
    }

    construct {
        client = new GitHub (tool.program, following, state);
    }

    protected override async Snapshot fetch () {
        var failed = new Snapshot (service);
        if (!tool.ready) {
            var downloading = new Snapshot (service) {
                status = Status.DOWNLOADING, message = _("Downloading the GitHub CLI…")
            };
            publish (downloading);
        }
        try {
            yield tool.ensure ();
        } catch (Error e) {
            failed.status = ERROR;
            failed.message = e.message;
            return failed;
        }
        return yield client.refresh ();
    }

    public override async void mark_read (Item item) throws Error {
        yield client.mark_read (item.id.replace ("notification:", ""));
        remove (NOTIFICATIONS, item.id);
    }
}

public class Lookout.AzureWatcher : Watcher {
    public AzTool tool { get; construct; }
    public AzureLogin login { get; construct; }
    private AzureDevOps client;

    public override Host host {
        get { return client; }
    }

    public AzureWatcher (AzTool tool, AzureLogin login, Soup.Session session, Store following, Store state) {
        Object (service: Service.AZURE, tool: tool, login: login, following: following, state: state);
        client = new AzureDevOps (login, session, following, state);
    }

    protected override async Snapshot fetch () {
        if (!tool.ready) {
            publish (new Snapshot (service) {
                status = Status.DOWNLOADING, message = _("Downloading the Azure CLI. This takes a few minutes.")
            });
        }
        try {
            yield tool.ensure ();
        } catch (Error e) {
            return new Snapshot (service) { status = Status.ERROR, message = e.message };
        }
        return yield client.refresh ();
    }
}
