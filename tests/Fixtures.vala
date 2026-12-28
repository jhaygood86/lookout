/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* What the test programs share: a scratch folder, programs standing in for the real ones, and a web server that
 * answers from a table. */
namespace Test_ {
    public class Folder : Object {
        public string path;

        public Folder () {
            try {
                path = DirUtils.make_tmp ("lookout-XXXXXX");
            } catch (FileError e) {
                error ("%s", e.message);
            }
        }

        public string file (string name) {
            return Path.build_filename (path, name);
        }

        public string write (string name, string text) {
            var at = file (name);
            DirUtils.create_with_parents (Path.get_dirname (at), 0700);
            try {
                FileUtils.set_contents (at, text);
            } catch (FileError e) {
                error ("%s", e.message);
            }
            return at;
        }

        public string program (string name, string script) {
            var at = write (name, "#!/bin/sh\n" + script);
            FileUtils.chmod (at, 0755);
            return at;
        }

        public string read (string name) {
            string text = "";
            try {
                FileUtils.get_contents (file (name), out text);
            } catch (FileError e) {
                debug ("%s", e.message);
            }
            return text;
        }

        public void remove () {
            Lookout.Tool.remove_tree (path);
        }
    }

    public class Web : Object {
        public class Answer : Object {
            public uint status = 200;
            public Bytes body = new Bytes (null);
            public string header_name = "";
            public string header_value = "";
        }

        public string url;
        /* By path, or by path and query, which wins */
        private HashTable<string, Answer> answers = new HashTable<string, Answer> (str_hash, str_equal);
        public GenericArray<string> asked = new GenericArray<string> ();
        public GenericArray<string> tokens = new GenericArray<string> ();
        /* What was sent with each POST, PUT and PATCH */
        public GenericArray<string> bodies = new GenericArray<string> ();
        /* Refuses POSTs from this one on, counting from nought; negative to take them all */
        public int refuse_posts_from = -1;
        public string agent = "";
        private Soup.Server server = new Soup.Server ("server-header", "test");

        public Web () {
            server.add_handler (null, (unused, message, path, query) => {
                var uri = message.get_uri ();
                var full = uri.get_query () != null ? path + "?" + uri.get_query () : path;
                asked.add (message.get_method () + " " + full);
                agent = message.get_request_headers ().get_one ("User-Agent") ?? "";
                var authorization = message.get_request_headers ().get_one ("Authorization");
                if (authorization != null) {
                    tokens.add (authorization);
                }
                if (message.get_method () == "POST" || message.get_method () == "PUT" || message.get_method () == "PATCH") {
                    var sent = new StringBuilder ();
                    var body = message.get_request_body ().flatten ();
                    sent.append_len ((string) body.get_data (), (ssize_t) body.get_size ());
                    if (refuse_posts_from >= 0 && bodies.length >= refuse_posts_from) {
                        message.set_status (500, null);
                        return;
                    }
                    bodies.add (sent.str);
                }
                var answer = answers[full] ?? answers[path];
                if (answer == null) {
                    message.set_status (404, null);
                    return;
                }
                message.set_status (answer.status, null);
                if (answer.header_name != "") {
                    message.get_response_headers ().append (answer.header_name, answer.header_value);
                }
                if (answer.body.get_size () > 0) {
                    message.get_response_body ().append_bytes (answer.body);
                }
            });
            try {
                server.listen_local (0, Soup.ServerListenOptions.IPV4_ONLY);
            } catch (Error e) {
                error ("%s", e.message);
            }
            var uri = server.get_uris ().data;
            url = "http://127.0.0.1:%d".printf (uri.get_port ());
        }

        public Answer on (string path, string body, uint status = 200) {
            var answer = new Answer () { status = status, body = new Bytes (body.data) };
            answers[path] = answer;
            return answer;
        }

        public void on_bytes (string path, Bytes body) {
            answers[path] = new Answer () { body = body };
        }

        public bool was_asked (string prefix) {
            foreach (unowned var line in asked.data) {
                if (line.has_prefix (prefix)) {
                    return true;
                }
            }
            return false;
        }
    }

    /* Runs an async piece of a test to its end */
    public void wait (MainLoop loop) {
        var limit = Timeout.add_seconds (20, () => {
            error ("The test took too long");
        });
        loop.run ();
        Source.remove (limit);
    }
}
