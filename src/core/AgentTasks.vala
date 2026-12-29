/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* Oculus Desktop's agent task service: a prompt and a folder go in, an answer and files come back. */
public class Lookout.AgentTasks : Object {
    private const string NAME = "com.oculusdesktop.AgentTasks";
    private const string OBJECT = "/com/oculusdesktop/AgentTasks";

    public class Agent : Object {
        public string id = "";
        public string name = "";
        public bool runs_tasks = false;
        public bool is_default = false;
    }

    public class Model : Object {
        /* What run () is given; "" for the one chosen for the agent */
        public string id = "";
        public string name = "";
        /* "cloud", "older" (an earlier version) or "local" */
        public string group = "";
    }

    public DBusConnection bus { get; construct; }
    public signal void changed (string task, string state, string message);
    private uint subscription = 0;

    public AgentTasks (DBusConnection bus) {
        Object (bus: bus);
    }

    construct {
        // A connection straight to the service, as the tests use, has no names on it
        subscription = bus.signal_subscribe (bus.unique_name != null ? NAME : null, NAME, "Changed", OBJECT, null, NONE,
            (connection, sender, path, iface, name, parameters) => {
                unowned string task, state, message;
                parameters.get ("(&s&s&s)", out task, out state, out message);
                changed (task, state, message);
            });
    }

    public void close () {
        bus.signal_unsubscribe (subscription);
    }

    private async Variant call (string method, Variant? arguments, string reply, UnixFDList? files = null) throws Error {
        return yield bus.call_with_unix_fd_list (NAME, OBJECT, NAME, method, arguments, new VariantType (reply),
                                                 NONE, 60000, files);
    }

    /* Whether this system has the service at all */
    public async bool available () {
        try {
            var reply = yield bus.call ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                "StartServiceByName", new Variant ("(su)", NAME, 0), new VariantType ("(u)"), NONE, -1);
            return reply != null;
        } catch (Error e) {
            return false;
        }
    }

    public async Agent[] agents () throws Error {
        var list = (yield call ("ListAgents", null, "(a(ssbb))")).get_child_value (0);
        Agent[] found = {};
        for (var i = 0; i < list.n_children (); i++) {
            var agent = new Agent ();
            list.get_child_value (i).get ("(ssbb)", out agent.id, out agent.name, out agent.runs_tasks, out agent.is_default);
            found += agent;
        }
        return found;
    }

    /* What @agent can review with, and the one chosen for it on this computer. Nothing from a service that is too old. */
    public async Model[] models (string agent, out string preferred) throws Error {
        preferred = "";
        Variant reply;
        try {
            reply = yield call ("ListModels", new Variant ("(s)", agent), "(a(sss)s)");
        } catch (DBusError.UNKNOWN_METHOD e) {
            return {};
        }
        var list = reply.get_child_value (0);
        preferred = reply.get_child_value (1).get_string ();
        Model[] found = {};
        for (var i = 0; i < list.n_children (); i++) {
            var model = new Model ();
            list.get_child_value (i).get ("(sss)", out model.id, out model.name, out model.group);
            found += model;
        }
        return found;
    }

    public async string run (string title, string prompt, string folder, string agent, bool commands,
                             string model = "") throws Error {
        var files = new UnixFDList ();
        var descriptor = Posix.open (folder, Posix.O_RDONLY);
        if (descriptor < 0) {
            throw new IOError.FAILED (_("The private copy could not be opened"));
        }
        var index = files.append (descriptor);
        Posix.close (descriptor);
        var options = new VariantBuilder (new VariantType ("a{sv}"));
        options.add ("{sv}", "agent", new Variant.string (agent));
        options.add ("{sv}", "commands", new Variant.boolean (commands));
        if (model != "") {
            options.add ("{sv}", "model", new Variant.string (model));
        }
        var reply = yield call ("Run", new Variant ("(ssha{sv})", title, prompt, index, options), "(s)", files);
        return reply.get_child_value (0).get_string ();
    }

    public async void status (string task, out string state, out string message) throws Error {
        var reply = yield call ("Status", new Variant ("(s)", task), "(ss)");
        state = reply.get_child_value (0).get_string ();
        message = reply.get_child_value (1).get_string ();
    }

    /* The agent's answer, and the text of the file called @wanted among what it left, or null */
    public async void result (string task, string wanted, out string answer, out string? file) throws Error {
        var reply = yield call ("Result", new Variant ("(s)", task), "(sa(say))");
        answer = reply.get_child_value (0).get_string ();
        file = null;
        var files = reply.get_child_value (1);
        for (var i = 0; i < files.n_children (); i++) {
            var entry = files.get_child_value (i);
            if (entry.get_child_value (0).get_string () != wanted) {
                continue;
            }
            var data = entry.get_child_value (1).get_data_as_bytes ();
            var text = new StringBuilder ();
            text.append_len ((string) data.get_data (), (ssize_t) data.get_size ());
            if (text.str.validate ()) {
                file = text.str;
            }
        }
    }

    public async void cancel (string task) throws Error {
        yield call ("Cancel", new Variant ("(s)", task), "()");
    }

    public async void remove (string task) throws Error {
        yield call ("Remove", new Variant ("(s)", task), "()");
    }
}
