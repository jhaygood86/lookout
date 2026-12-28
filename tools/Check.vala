/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* A developer's check against the real services, read-only: fetches the tools, asks, and says how much came back.
 * Run it inside the app's sandbox: lookout-check github OWNER, or lookout-check azure ORGANIZATION. It keeps what it
 * follows in a temporary folder, and prints counts and warnings, not what was found. */
using Lookout;

async void check (Service service, string follow, MainLoop loop) {
    try {
        var work = DirUtils.make_tmp ("lookout-check-XXXXXX");
        var following = new Store (Path.build_filename (work, "following.json"));
        var state = new Store (Path.build_filename (work, "state.json"));
        following.set_following (service, follow, true);
        var session = new Soup.Session ();

        Snapshot snapshot;
        GenericArray<FollowGroup> groups;
        if (service == GITHUB) {
            var tool = new GhTool (Paths.tools (), session);
            yield tool.ensure ();
            var client = new GitHub (tool.program, following, state);
            snapshot = yield client.refresh ();
            groups = yield client.candidates ();
        } else {
            var tool = new AzTool (Paths.tools (), session);
            yield tool.ensure ();
            var login = new AzureLogin (
                Path.build_filename (Environment.get_home_dir (), ".azure"), Paths.sign_ins (), tool.interpreter,
                "/app/libexec/lookout/token-helper.py"
            ) { az = tool.program };
            var client = new AzureDevOps (login, session, following, state);
            snapshot = yield client.refresh ();
            groups = yield client.candidates ();
            print ("organizations reached: %u, sign-ins needing attention: %u\n",
                   client.reaches.length, client.expired.length);
        }

        print ("status %d %s\n", snapshot.status, snapshot.message);
        for (int s = Section.ATTENTION; s <= Section.REPOSITORIES; s++) {
            var items = snapshot.items ((Section) s);
            var linked = 0;
            foreach (unowned var item in items.data) {
                if (item.url.has_prefix ("https://")) {
                    linked++;
                }
            }
            print ("%s: %u (%d with links)\n", ((Section) s).title (service), items.length, linked);
        }
        print ("contribution days: %d, groups to follow: %u\n", snapshot.contributions.length, groups.length);
        foreach (unowned var group in groups.data) {
            print ("  a group of %u rows\n", group.rows.length);
        }
        Tool.remove_tree (work);
    } catch (Error e) {
        print ("failed: %s\n", e.message);
    }
    loop.quit ();
}

int main (string[] args) {
    if (args.length != 3) {
        printerr ("usage: %s github|azure NAME\n", args[0]);
        return 2;
    }
    var loop = new MainLoop ();
    check.begin (args[1] == "azure" ? Service.AZURE : Service.GITHUB, args[2], loop);
    loop.run ();
    return 0;
}
