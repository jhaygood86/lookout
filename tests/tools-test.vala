/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

using Lookout;

namespace ToolsTest {
    public class Fixture : Object {
        public Test_.Folder folder = new Test_.Folder ();
        public Test_.Web web = new Test_.Web ();
        public Soup.Session session = new Soup.Session ();
    }

    /* A release as GitHub publishes one, holding a gh that says which version it is */
    private void publish (Fixture f, string version, bool honest = true) {
        var name = "gh_%s_linux_%s".printf (version, Posix.utsname ().machine == "aarch64" ? "arm64" : "amd64");
        f.folder.program (name + "/bin/gh", "echo " + version + "\n");
        try {
            var tarball = f.folder.file (name + ".tar.gz");
            var status = 0;
            Process.spawn_sync (f.folder.path, { "tar", "-czf", tarball, name }, null, SpawnFlags.SEARCH_PATH, null,
                                null, null, out status);
            Process.check_wait_status (status);
            uint8[] data;
            FileUtils.get_data (tarball, out data);
            var bytes = new Bytes (data);
            var sum = honest ? Checksum.compute_for_bytes (ChecksumType.SHA256, bytes) : "0";
            f.web.on_bytes ("/archive", bytes);
            f.web.on ("/sums", "%s  %s.tar.gz\n".printf (sum, name));
            f.web.on ("/latest", """{"tag_name":"v%s","assets":[
                {"name":"%s.tar.gz","browser_download_url":"%s/archive"},
                {"name":"gh_%s_checksums.txt","browser_download_url":"%s/sums"}]}""".printf (
                    version, name, f.web.url, version, f.web.url));
        } catch (Error e) {
            error ("%s", e.message);
        }
    }

    private Error? ensure (Tool tool) {
        Error? failure = null;
        var loop = new MainLoop ();
        tool.ensure.begin (null, (o, r) => {
            try {
                tool.ensure.end (r);
            } catch (Error e) {
                failure = e;
            }
            loop.quit ();
        });
        Test_.wait (loop);
        return failure;
    }

    /* Makes the last check look a week old */
    private void age (string path) {
        try {
            var then = new DateTime.now_utc ().add_days (-7);
            var info = new FileInfo ();
            info.set_attribute_uint64 (FileAttribute.TIME_MODIFIED, then.to_unix ());
            File.new_for_path (path).set_attributes_from_info (info, FileQueryInfoFlags.NONE);
        } catch (Error e) {
            error ("%s", e.message);
        }
    }

    void gh_is_fetched_and_kept_current () {
        var f = new Fixture ();
        publish (f, "1.0.0");
        var tool = new GhTool (f.folder.file ("tools"), f.session, f.web.url + "/latest");
        assert_false (tool.ready);
        assert_true (ensure (tool) == null);
        assert_true (tool.ready);
        assert_true ("1.0.0" in f.folder.read ("tools/gh"));
        assert_cmpstr (f.web.agent, CompareOperator.EQ, "Lookout");

        // Not asked again the same day
        var asked = f.web.asked.length;
        assert_true (ensure (tool) == null);
        assert_cmpuint (f.web.asked.length, CompareOperator.EQ, asked);

        publish (f, "1.1.0");
        age (f.folder.file ("tools/gh.version"));
        assert_true (ensure (tool) == null);
        assert_true ("1.1.0" in f.folder.read ("tools/gh"));
        f.folder.remove ();
    }

    void a_bad_download_is_not_used () {
        var f = new Fixture ();
        var tool = new GhTool (f.folder.file ("tools"), f.session, f.web.url + "/latest");
        publish (f, "1.0.0", false);
        var failure = ensure (tool);
        assert_true (failure is ToolError.UNAVAILABLE);
        assert_false (tool.ready);

        publish (f, "1.0.0");
        assert_true (ensure (tool) == null);

        // A bad update leaves the copy there is
        publish (f, "2.0.0", false);
        age (f.folder.file ("tools/gh.version"));
        GLib.Test.expect_message (null, LogLevelFlags.LEVEL_WARNING, "*Could not update gh*");
        assert_true (ensure (tool) == null);
        GLib.Test.assert_expected_messages ();
        assert_true ("1.0.0" in f.folder.read ("tools/gh"));
        f.folder.remove ();
    }

    /* Stands in for python3: makes an environment whose pip writes an az */
    private string fake_python (Fixture f) {
        return f.folder.program ("python3", """mkdir -p "$4/bin"
cat > "$4/bin/pip" <<'END'
#!/bin/sh
for last; do :; done
[ -f "$(dirname "$0")/../../../broken" ] && exit 1
printf '#!/bin/sh\necho %s\n' "$last" > "$(dirname "$0")/az"
chmod +x "$(dirname "$0")/az"
END
chmod +x "$4/bin/pip"
""");
    }

    void az_is_swapped_in_whole () {
        var f = new Fixture ();
        f.web.on ("/index", """{"info":{"version":"2.0.0"}}""");
        var tool = new AzTool (f.folder.file ("tools"), f.session, f.web.url + "/index", fake_python (f));
        assert_true (ensure (tool) == null);
        assert_true ("azure-cli==2.0.0" in f.folder.read ("tools/az/bin/az"));

        f.web.on ("/index", """{"info":{"version":"2.1.0"}}""");
        age (f.folder.file ("tools/az.version"));
        assert_true (ensure (tool) == null);
        assert_true ("azure-cli==2.1.0" in f.folder.read ("tools/az/bin/az"));
        assert_false (FileUtils.test (f.folder.file ("tools/az-2.0.0"), FileTest.EXISTS));

        f.web.on ("/index", """{"info":{"version":"2.2.0"}}""");
        f.folder.write ("broken", "");
        age (f.folder.file ("tools/az.version"));
        GLib.Test.expect_message (null, LogLevelFlags.LEVEL_WARNING, "*Could not update az*");
        assert_true (ensure (tool) == null);
        GLib.Test.assert_expected_messages ();
        assert_true ("azure-cli==2.1.0" in f.folder.read ("tools/az/bin/az"));
        f.folder.remove ();
    }

    public int main (string[] args) {
        GLib.Test.init (ref args);
        GLib.Test.add_func ("/tools/gh/current", gh_is_fetched_and_kept_current);
        GLib.Test.add_func ("/tools/gh/bad", a_bad_download_is_not_used);
        GLib.Test.add_func ("/tools/az", az_is_swapped_in_whole);
        return GLib.Test.run ();
    }
}
