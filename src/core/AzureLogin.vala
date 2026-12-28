/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* The sign-ins: a private copy of the person's ~/.azure, and one folder for each account added here. Their own
 * folder is only ever read. */
public class Lookout.AzureLogin : Object {
    private const string[] FILES = { "azureProfile.json", "msal_token_cache.json", "config", "clouds.config" };

    /* The person's own ~/.azure */
    public string host { get; construct; }
    /* The app's folder of sign-ins */
    public string directory { get; construct; }
    public string python { get; set; }
    public string helper { get; construct; }
    public string az { get; set; default = "az"; }

    public class Account : Object {
        public string username { get; set; default = ""; }
        public string tenant { get; set; default = ""; }
    }

    public AzureLogin (string host, string directory, string python, string helper) {
        Object (host: host, directory: directory, python: python, helper: helper);
    }

    private string copy {
        owned get { return Path.build_filename (directory, "host"); }
    }

    /* Copies the person's sign-in when it is newer than the copy, as after another `az login` */
    public void sync () {
        foreach (unowned var name in FILES) {
            var source = Path.build_filename (host, name);
            var target = Path.build_filename (copy, name);
            var stamp = target + ".source";
            Posix.Stat info;
            if (Posix.stat (source, out info) != 0) {
                continue;
            }
            var modified = "%lld.%lld".printf ((int64) info.st_mtim.tv_sec, (int64) info.st_mtim.tv_nsec);
            try {
                string last = "";
                if (FileUtils.test (stamp, FileTest.EXISTS)) {
                    FileUtils.get_contents (stamp, out last);
                }
                if (last == modified && FileUtils.test (target, FileTest.EXISTS)) {
                    continue;
                }
                uint8[] data;
                FileUtils.get_data (source, out data);
                DirUtils.create_with_parents (copy, 0700);
                FileUtils.set_contents_full (target, (string) data, data.length, FileSetContentsFlags.CONSISTENT, 0600);
                FileUtils.set_contents (stamp, modified);
            } catch (FileError e) {
                warning ("Could not copy the Azure sign-in: %s", e.message);
            }
        }
    }

    /* Every sign-in folder, the newest added first */
    public string[] folders () {
        string[] added = {};
        try {
            var dir = Dir.open (directory);
            string? name;
            while ((name = dir.read_name ()) != null) {
                if (name.has_prefix ("added-")) {
                    added += Path.build_filename (directory, name);
                }
            }
        } catch (FileError e) {
            debug ("No sign-ins yet: %s", e.message);
        }
        var sorted = new GenericArray<string> ();
        foreach (unowned var path in added) {
            sorted.add (path);
        }
        sorted.sort ((a, b) => strcmp (b, a));
        string[] result = {};
        foreach (unowned var path in sorted.data) {
            result += path;
        }
        result += copy;
        return result;
    }

    private async string run_helper (string[] arguments, Cancellable? cancellable) throws Error {
        string[] argv = { python, "-I", helper };
        foreach (unowned var argument in arguments) {
            argv += argument;
        }
        foreach (var folder in folders ()) {
            argv += folder;
        }
        try {
            return yield new Command ().run (argv, null, cancellable);
        } catch (CommandError e) {
            throw new CommandError.FAILED ("%s", explain (e.message));
        }
    }

    /* The helper says what went wrong with a code of its own, which is not something to show as it is */
    private static string explain (string said) {
        string code = "";
        try {
            code = Data.text (Data.object (Data.parse (said)), "error");
        } catch (Error e) {
            return said;
        }
        switch (code) {
            case "":
                return said;
            case "no-account":
            case "interaction_required":
            case "invalid_grant":
                return _("The Azure sign-in has expired. Sign in again.");
            default:
                return _("The Azure sign-in could not be read (%s)").printf (Data.clean (code, 40));
        }
    }

    public virtual async Account[] accounts (Cancellable? cancellable = null) throws Error {
        sync ();
        var answer = Data.parse (yield run_helper ({ "accounts" }, cancellable));
        Account[] found = {};
        foreach (unowned var node in Data.objects (Data.root_array (answer))) {
            found += new Account () { username = Data.text (node, "username"), tenant = Data.text (node, "tenant") };
        }
        return found;
    }

    /* A token of @account in @tenant for "ado" or "arm" */
    public virtual async string token (string account, string tenant, string resource,
                                       Cancellable? cancellable = null) throws Error {
        var answer = Data.object (Data.parse (yield run_helper ({ "token", account, tenant, resource }, cancellable)));
        return Data.text (answer, "token");
    }

    /* `az login` in the browser, into a folder of its own so that no account replaces another */
    public async void sign_in (string? tenant, Cancellable? cancellable = null) throws Error {
        var folder = Path.build_filename (directory, "added-%lld".printf (new DateTime.now_utc ().to_unix ()));
        DirUtils.create_with_parents (folder, 0700);
        var command = new Command ();
        command.setenv ("AZURE_CONFIG_DIR", folder);
        command.setenv ("AZURE_CORE_LOGIN_EXPERIENCE_V2", "off");
        command.setenv ("AZURE_CORE_COLLECT_TELEMETRY", "false");
        string[] argv = { az, "login", "--allow-no-subscriptions", "--only-show-errors", "--output", "none" };
        if (tenant != null && tenant != "") {
            argv += "--tenant";
            argv += tenant;
        }
        try {
            yield command.run (argv, null, cancellable);
        } catch (Error e) {
            Tool.remove_tree (folder);
            throw e;
        }
    }
}
