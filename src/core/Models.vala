/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* What a popover shows, whichever service it came from. */
namespace Lookout {
    public enum Service {
        GITHUB,
        AZURE;

        public string to_key () {
            return this == GITHUB ? "github" : "azure";
        }

        public string title () {
            return this == GITHUB ? "GitHub" : "Azure DevOps";
        }
    }

    public enum Section {
        ATTENTION,
        NOTIFICATIONS,
        PULLS,
        ASSIGNED,
        RUNNING,
        REPOSITORIES;

        public string title (Service service) {
            switch (this) {
                case ATTENTION: return _("Needs Attention");
                case NOTIFICATIONS: return _("Notifications");
                case PULLS: return _("My Pull Requests");
                case ASSIGNED: return service == Service.GITHUB ? _("Assigned Issues") : _("My Work Items");
                case RUNNING: return service == Service.GITHUB ? _("Running Actions") : _("Running Pipelines");
                default: return _("Repositories");
            }
        }
    }

    public enum ItemState {
        NONE,
        SUCCESS,
        FAILURE,
        PENDING,
        REVIEW,
        UNREAD,
        ISSUE;

        public string icon_name () {
            switch (this) {
                case SUCCESS: return "process-completed-symbolic";
                case FAILURE: return "process-error-symbolic";
                case PENDING: return "content-loading-symbolic";
                case REVIEW: return "view-reveal-symbolic";
                case UNREAD: return "mail-unread-symbolic";
                case ISSUE: return "dialog-information-symbolic";
                default: return "folder-symbolic";
            }
        }
    }

    public class Item : Object {
        /* Unique within its snapshot; dismissals are saved under it */
        public string id { get; set; default = ""; }
        public string title { get; set; default = ""; }
        public string subtitle { get; set; default = ""; }
        public string url { get; set; default = ""; }
        /* "owner/name" for GitHub, "org/project/name" for Azure DevOps; empty when not known */
        public string repo { get; set; default = ""; }
        public ItemState state { get; set; default = ItemState.NONE; }
        /* A failure the person may hide */
        public bool dismissable { get; set; default = false; }
        /* A notification that can be marked read */
        public bool markable { get; set; default = false; }
        /* Seconds since the epoch, for ordering */
        public int64 updated { get; set; default = 0; }
    }

    public enum Status {
        LOADING,
        READY,
        /* A tool is being fetched */
        DOWNLOADING,
        SIGNED_OUT,
        RATE_LIMITED,
        ERROR
    }

    public class Snapshot : Object {
        public Service service { get; construct; }
        public Status status { get; set; default = Status.LOADING; }
        /* What to say when the status is not READY, or what went partly wrong when it is */
        public string message { get; set; default = ""; }
        public GenericArray<Item>[] sections;
        /* Contribution levels 0 to 4, oldest first; empty for Azure DevOps */
        public int[] contributions = {};
        public int contributions_total = 0;

        public Snapshot (Service service) {
            Object (service: service);
        }

        construct {
            sections = new GenericArray<Item>[Section.REPOSITORIES + 1];
            for (var i = 0; i < sections.length; i++) {
                sections[i] = new GenericArray<Item> ();
            }
        }

        public unowned GenericArray<Item> items (Section section) {
            return sections[section];
        }

        public void add (Section section, Item item) {
            sections[section].add (item);
        }

        /* The count the panel shows: what waits on the person */
        public uint attention_count () {
            return sections[Section.ATTENTION].length + sections[Section.NOTIFICATIONS].length;
        }

        public bool running () {
            return sections[Section.RUNNING].length > 0;
        }
    }
}

/* What can be followed in one service, grouped by owner or by account and tenant. */
namespace Lookout {
    public class Followable : Object {
        /* "owner", "owner/name", "org", "org/project" or "org/project/name" */
        public string key { get; set; default = ""; }
        public string title { get; set; default = ""; }
        public bool following { get; set; default = false; }
        /* Only a repository can have a checkout */
        public bool repository { get; set; default = false; }
        /* The checkout's folder as the person knows it; empty when none */
        public string checkout { get; set; default = ""; }
        public bool checkout_missing { get; set; default = false; }
        /* The accounts that reach an Azure DevOps organization, when there is more than one */
        public string[] accounts = {};
        public int account { get; set; default = 0; }
        public int depth { get; set; default = 0; }
    }

    public class FollowGroup : Object {
        public string title { get; set; default = ""; }
        /* Set when this account or tenant has to be signed in again */
        public string sign_in { get; set; default = ""; }
        public string tenant { get; set; default = ""; }
        public GenericArray<Followable> rows = new GenericArray<Followable> ();
    }
}
