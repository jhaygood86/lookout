/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* gh and the Azure CLI, fetched into the app's own data when first needed and kept current. A new copy is put
 * beside the one in use and swapped in only once it works, so a failed update costs nothing. After
 * orbylis-marquee's YtDlpManager. */
namespace Lookout {
    public errordomain ToolError {
        /* There is no working copy and one could not be fetched */
        UNAVAILABLE,
        /* A download did not match its checksum */
        VERIFY
    }

    public abstract class Tool : Object {
        private const int64 CHECK_EVERY = 24 * 60 * 60;
        /* A download that has not finished in this long was abandoned */
        private const int64 STALE_LOCK = 30 * 60;

        public string directory { get; construct; }
        public Soup.Session session { get; construct; }

        private bool busy = false;
        private signal void finished ();

        /* The name, and the program to run once it is there */
        public abstract string name { get; }
        public abstract string program { owned get; }

        public bool ready {
            get { return FileUtils.test (program, FileTest.IS_EXECUTABLE); }
        }

        /* The newest version there is */
        protected abstract async string latest (Cancellable? cancellable) throws Error;
        /* Fetches @version and makes it the one in use */
        protected abstract async void install (string version, Cancellable? cancellable) throws Error;

        private string version_path {
            owned get { return Path.build_filename (directory, name + ".version"); }
        }

        /* Fetches what is missing and, once a day, looks for a newer release. Only having no copy is an error. */
        public async void ensure (Cancellable? cancellable = null) throws Error {
            while (busy) {
                var id = finished.connect (() => ensure.callback ());
                yield;
                disconnect (id);
            }

            if (ready && !due ()) {
                return;
            }

            busy = true;
            Error? failure = null;
            var locked = false;
            try {
                DirUtils.create_with_parents (directory, 0700);
                locked = yield lock_directory (cancellable);
                // The other process may have done it while this one waited
                if (!ready || due ()) {
                    var version = yield latest (cancellable);
                    string installed = "";
                    if (FileUtils.test (version_path, FileTest.EXISTS)) {
                        FileUtils.get_contents (version_path, out installed);
                    }
                    if (!ready || installed.strip () != version) {
                        yield install (version, cancellable);
                    }
                    // Written last: its time is when this was last checked
                    FileUtils.set_contents (version_path, version);
                }
            } catch (Error e) {
                failure = e;
            }
            if (locked) {
                DirUtils.remove (lock_path ());
            }
            busy = false;
            Idle.add (() => {
                finished ();
                return Source.REMOVE;
            });

            if (failure is IOError.CANCELLED) {
                throw failure;
            }
            if (!ready) {
                throw new ToolError.UNAVAILABLE (
                    _("%s could not be downloaded. %s"), name, failure != null ? failure.message : ""
                );
            }
            if (failure != null) {
                warning ("Could not update %s: %s", name, failure.message);
            }
        }

        private bool due () {
            Posix.Stat info;
            return Posix.stat (version_path, out info) != 0
                || new DateTime.now_utc ().to_unix () - info.st_mtime > CHECK_EVERY;
        }

        private string lock_path () {
            return Path.build_filename (directory, name + ".lock");
        }

        private async bool lock_directory (Cancellable? cancellable) throws Error {
            while (DirUtils.create (lock_path (), 0700) != 0) {
                Posix.Stat info;
                if (Posix.stat (lock_path (), out info) == 0
                    && new DateTime.now_utc ().to_unix () - info.st_mtime > STALE_LOCK) {
                    DirUtils.remove (lock_path ());
                    continue;
                }
                if (cancellable != null) {
                    cancellable.set_error_if_cancelled ();
                }
                Timeout.add (500, () => {
                    lock_directory.callback ();
                    return Source.REMOVE;
                });
                yield;
            }
            return true;
        }

        protected async Bytes fetch (string url, Cancellable? cancellable) throws Error {
            var message = new Soup.Message ("GET", url);
            if (message == null) {
                throw new ToolError.UNAVAILABLE (_("Not an address: %s"), url);
            }
            // GitHub refuses a request that does not say what is asking
            message.request_headers.replace ("User-Agent", "Lookout");
            var bytes = yield session.send_and_read_async (message, Priority.DEFAULT, cancellable);
            if (message.status_code != 200) {
                throw new ToolError.UNAVAILABLE (_("%s answered %u"), message.uri.get_host (), message.status_code);
            }
            return bytes;
        }

        /* Removes a folder and all in it, without following links */
        public static void remove_tree (string path) {
            if (FileUtils.test (path, FileTest.IS_DIR) && !FileUtils.test (path, FileTest.IS_SYMLINK)) {
                try {
                    var dir = Dir.open (path);
                    string? entry;
                    while ((entry = dir.read_name ()) != null) {
                        remove_tree (Path.build_filename (path, entry));
                    }
                } catch (FileError e) {
                    warning ("%s", e.message);
                }
            }
            FileUtils.remove (path);
        }
    }

    public class GhTool : Tool {
        public string releases { get; construct; }

        public override string name { get { return "gh"; } }

        public override string program {
            owned get { return Path.build_filename (directory, "gh"); }
        }

        public GhTool (string directory, Soup.Session session,
                       string releases = "https://api.github.com/repos/cli/cli/releases/latest") {
            Object (directory: directory, session: session, releases: releases);
        }

        private HashTable<string, string> assets = new HashTable<string, string> (str_hash, str_equal);

        protected override async string latest (Cancellable? cancellable) throws Error {
            var bytes = yield fetch (releases, cancellable);
            var release = Data.object (Data.parse ((string) terminated (bytes)));
            var version = Data.text (release, "tag_name").replace ("v", "");
            if (!Regex.match_simple ("^[0-9]+\\.[0-9]+\\.[0-9]+$", version)) {
                throw new ToolError.UNAVAILABLE (_("Unexpected release: %s"), Data.clean (version, 40));
            }
            assets.remove_all ();
            foreach (unowned var asset in Data.objects (Data.array (release, "assets"))) {
                assets[Data.text (asset, "name")] = Data.text (asset, "browser_download_url");
            }
            return version;
        }

        /* Bytes as a string needs the terminating zero the download does not have */
        public static uint8[] terminated (Bytes bytes) {
            var data = new uint8[bytes.get_size () + 1];
            Memory.copy (data, bytes.get_data (), bytes.get_size ());
            return data;
        }

        protected override async void install (string version, Cancellable? cancellable) throws Error {
            var machine = Posix.utsname ().machine == "aarch64" ? "arm64" : "amd64";
            var archive = "gh_%s_linux_%s".printf (version, machine);
            var sums_name = "gh_%s_checksums.txt".printf (version);
            if (!assets.contains (archive + ".tar.gz") || !assets.contains (sums_name)) {
                throw new ToolError.UNAVAILABLE (_("The release has no %s"), archive);
            }

            var sums = (string) terminated (yield fetch (assets[sums_name], cancellable));
            var bytes = yield fetch (assets[archive + ".tar.gz"], cancellable);
            verify (bytes, sums, archive + ".tar.gz");

            var work = Path.build_filename (directory, "gh.new");
            remove_tree (work);
            DirUtils.create_with_parents (work, 0700);
            var tarball = Path.build_filename (work, "gh.tar.gz");
            FileUtils.set_data (tarball, bytes.get_data ());
            yield new Command ().run (
                { "tar", "--no-same-owner", "-xzf", tarball, "-C", work, archive + "/bin/gh" }, null, cancellable
            );

            var unpacked = Path.build_filename (work, archive, "bin", "gh");
            FileUtils.chmod (unpacked, 0755);
            if (FileUtils.rename (unpacked, program) != 0) {
                throw new ToolError.UNAVAILABLE (_("Could not put %s in place"), name);
            }
            remove_tree (work);
        }

        public static void verify (Bytes bytes, string sums, string file) throws ToolError {
            var actual = Checksum.compute_for_bytes (ChecksumType.SHA256, bytes);
            foreach (unowned var line in sums.split ("\n")) {
                var words = line.strip ().split (" ");
                if (words.length >= 2 && words[words.length - 1] == file && words[0].down () == actual) {
                    return;
                }
            }
            throw new ToolError.VERIFY (_("%s does not match its checksum"), file);
        }
    }

    /* The Azure CLI in a Python environment of its own. A new one is built beside the old and a link moved over,
     * as an environment cannot be moved once made. */
    public class AzTool : Tool {
        public string index { get; construct; }
        public string python { get; construct; }

        public override string name { get { return "az"; } }

        public override string program {
            owned get { return Path.build_filename (directory, "az", "bin", "az"); }
        }

        /* The environment's Python, which has the sign-in library the token helper uses */
        public string interpreter {
            owned get { return Path.build_filename (directory, "az", "bin", "python3"); }
        }

        public AzTool (string directory, Soup.Session session,
                       string index = "https://pypi.org/pypi/azure-cli/json", string python = "python3") {
            Object (directory: directory, session: session, index: index, python: python);
        }

        protected override async string latest (Cancellable? cancellable) throws Error {
            var bytes = yield fetch (index, cancellable);
            var root = Data.object (Data.parse ((string) GhTool.terminated (bytes)));
            var version = Data.text (Data.child (root, "info"), "version");
            if (!Regex.match_simple ("^[0-9]+\\.[0-9]+\\.[0-9]+$", version)) {
                throw new ToolError.UNAVAILABLE (_("Unexpected release: %s"), Data.clean (version, 40));
            }
            return version;
        }

        protected override async void install (string version, Cancellable? cancellable) throws Error {
            var target = "az-" + version;
            var path = Path.build_filename (directory, target);
            remove_tree (path);
            var command = new Command ();
            command.setenv ("PIP_DISABLE_PIP_VERSION_CHECK", "1");
            try {
                yield command.run ({ python, "-I", "-m", "venv", path }, null, cancellable);
                yield command.run ({
                    Path.build_filename (path, "bin", "pip"), "install", "--quiet", "--only-binary=:all:",
                    "azure-cli==" + version
                }, null, cancellable);
            } catch (Error e) {
                remove_tree (path);
                throw e;
            }

            var link = Path.build_filename (directory, "az");
            var next = link + ".next";
            FileUtils.remove (next);
            if (FileUtils.symlink (target, next) != 0 || FileUtils.rename (next, link) != 0) {
                throw new ToolError.UNAVAILABLE (_("Could not put %s in place"), name);
            }

            var dir = Dir.open (directory);
            string? entry;
            while ((entry = dir.read_name ()) != null) {
                if (entry.has_prefix ("az-") && entry != target) {
                    remove_tree (Path.build_filename (directory, entry));
                }
            }
        }
    }
}
