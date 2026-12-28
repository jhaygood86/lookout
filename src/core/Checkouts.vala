/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* Folders where repositories are checked out: which repository a folder is of, and making new ones. */
namespace Lookout.Checkouts {
    /* The repository key of a remote's address, with the service it belongs to; false for anything else */
    public bool parse_remote (string remote, out Service service, out string repo) {
        service = GITHUB;
        repo = "";
        var url = remote.strip ();
        // scp-like: git@host:path
        MatchInfo match;
        string host, path;
        if (/^(?:[A-Za-z0-9._-]+@)?([A-Za-z0-9.-]+):([^\/].*)$/.match (url, 0, out match)) {
            host = match.fetch (1).down ();
            path = match.fetch (2);
        } else if (/^(?:https|ssh):\/\/(?:[^\/@]*@)?([A-Za-z0-9.-]+)(?::[0-9]+)?\/(.+)$/.match (url, 0, out match)) {
            host = match.fetch (1).down ();
            path = match.fetch (2);
        } else {
            return false;
        }

        if (path.has_suffix ("/")) {
            path = path.substring (0, path.length - 1);
        }
        var parts = path.split ("/");
        for (var i = 0; i < parts.length; i++) {
            parts[i] = Uri.unescape_string (parts[i]) ?? parts[i];
        }

        if (host == "github.com" && parts.length == 2) {
            var name = parts[1].has_suffix (".git") ? parts[1].substring (0, parts[1].length - 4) : parts[1];
            repo = parts[0] + "/" + name;
            return true;
        }

        service = AZURE;
        if (host == "dev.azure.com" && parts.length == 4 && parts[2] == "_git") {
            repo = "%s/%s/%s".printf (parts[0], parts[1], parts[3]);
            return true;
        }
        // git@ssh.dev.azure.com:v3/organization/project/repository
        if ((host == "ssh.dev.azure.com" || host == "vs-ssh.visualstudio.com") && parts.length == 4 && parts[0] == "v3") {
            repo = "%s/%s/%s".printf (parts[1], parts[2], parts[3]);
            return true;
        }
        if (host.has_suffix (".visualstudio.com")) {
            var organization = host.split (".")[0];
            var at = parts.length == 4 && parts[0] == "DefaultCollection" ? 1 : 0;
            if (parts.length - at == 3 && parts[at + 1] == "_git") {
                repo = "%s/%s/%s".printf (organization, parts[at], parts[at + 2]);
                return true;
            }
        }
        return false;
    }

    /* The git configuration of a checkout, following the link a worktree has in place of a folder */
    private string? config_of (string folder) {
        var git = Path.build_filename (folder, ".git");
        try {
            if (FileUtils.test (git, FileTest.IS_DIR)) {
                return Path.build_filename (git, "config");
            }
            string link;
            FileUtils.get_contents (git, out link);
            if (!link.has_prefix ("gitdir:")) {
                return null;
            }
            var directory = link.substring (7).strip ();
            if (!Path.is_absolute (directory)) {
                directory = Path.build_filename (folder, directory);
            }
            var common = Path.build_filename (directory, "commondir");
            if (FileUtils.test (common, FileTest.EXISTS)) {
                string at;
                FileUtils.get_contents (common, out at);
                at = at.strip ();
                directory = Path.is_absolute (at) ? at : Path.build_filename (directory, at);
            }
            return Path.build_filename (directory, "config");
        } catch (FileError e) {
            return null;
        }
    }

    public string[] remotes (string folder) {
        string[] found = {};
        var config = config_of (folder);
        if (config == null) {
            return found;
        }
        try {
            string text;
            FileUtils.get_contents (config, out text);
            var remote = false;
            foreach (unowned var line in text.split ("\n")) {
                var trimmed = line.strip ();
                if (trimmed.has_prefix ("[")) {
                    remote = trimmed.has_prefix ("[remote ");
                } else if (remote && trimmed.has_prefix ("url")) {
                    var equals = trimmed.index_of_char ('=');
                    if (equals > 0 && trimmed.substring (0, equals).strip () == "url") {
                        found += trimmed.substring (equals + 1).strip ();
                    }
                }
            }
        } catch (FileError e) {
            debug ("%s", e.message);
        }
        return found;
    }

    /* The remote of @folder that is @repo, or null when it has none */
    public string? remote_for (string folder, Service service, string repo) {
        foreach (unowned var remote in remotes (folder)) {
            Service found;
            string name;
            if (parse_remote (remote, out found, out name) && found == service && name.down () == repo.down ()) {
                return remote;
            }
        }
        return null;
    }

    /* The address to clone over HTTPS, and the one for SSH */
    public void addresses (Service service, string repo, out string https, out string ssh) {
        var parts = repo.split ("/");
        if (service == GITHUB) {
            https = "https://github.com/%s.git".printf (repo);
            ssh = "git@github.com:%s.git".printf (repo);
            return;
        }
        for (var i = 0; i < parts.length; i++) {
            parts[i] = Uri.escape_string (parts[i], null, false);
        }
        https = "https://dev.azure.com/%s/%s/_git/%s".printf (parts[0], parts[1], parts[2]);
        ssh = "git@ssh.dev.azure.com:v3/%s/%s/%s".printf (parts[0], parts[1], parts[2]);
    }

    private bool empty (string folder) {
        try {
            return Dir.open (folder).read_name () == null;
        } catch (FileError e) {
            return false;
        }
    }

    /* Clones @repo into a folder of its name under @parent and returns that folder. The credential, either a helper
     * program or a token, is given to this one command and not written into the checkout. */
    public async string clone (string git, Service service, string repo, string parent, bool use_ssh,
                               string? helper, string? token, Cancellable? cancellable = null) throws Error {
        var parts = repo.split ("/");
        var name = parts[parts.length - 1];
        if (name == "" || name == "." || name == ".." || name.has_prefix ("-")) {
            throw new IOError.INVALID_ARGUMENT (_("Not a repository name"));
        }
        var target = Path.build_filename (parent, name);
        if (FileUtils.test (target, FileTest.EXISTS) && !empty (target)) {
            throw new IOError.EXISTS (_("%s is there already and is not empty"), name);
        }

        string https, ssh;
        addresses (service, repo, out https, out ssh);
        var command = new Command ();
        command.setenv ("GIT_TERMINAL_PROMPT", "0");
        // Environment rather than arguments, which other programs can read
        var n = 0;
        if (helper != null) {
            command.setenv ("GIT_CONFIG_KEY_%d".printf (n), "credential.helper");
            command.setenv ("GIT_CONFIG_VALUE_%d".printf (n++), helper);
        }
        if (token != null) {
            command.setenv ("GIT_CONFIG_KEY_%d".printf (n), "http.https://dev.azure.com/.extraHeader");
            command.setenv ("GIT_CONFIG_VALUE_%d".printf (n++), "Authorization: Bearer " + token);
        }
        command.setenv ("GIT_CONFIG_COUNT", n.to_string ());
        yield command.run ({ git, "clone", "--quiet", "--", https, target }, null, cancellable);
        if (use_ssh) {
            yield command.run ({ git, "-C", target, "remote", "set-url", "origin", ssh }, null, cancellable);
        }
        return target;
    }
}
