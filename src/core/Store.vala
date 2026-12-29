/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* What the person chose and what has been seen, saved as one JSON file in the app's config folder. */
namespace Lookout {
    public class Checkout : Object {
        /* Where this app reaches the folder, which for one chosen through the portal is under /run/user */
        public string access_path { get; set; default = ""; }
        /* Where it really is, which is what people and the agent see */
        public string real_path { get; set; default = ""; }
    }

    /* Which account and tenant reach an Azure DevOps organization */
    public class Route : Object {
        public string account { get; set; default = ""; }
        public string tenant { get; set; default = ""; }
    }

    public class Store : Object {
        private const int REMEMBERED = 500;

        public string path { get; construct; }
        public signal void changed ();

        private HashTable<string, GenericSet<string>> follows = new HashTable<string, GenericSet<string>> (str_hash, str_equal);
        private HashTable<string, GenericArray<string>> dismissed = new HashTable<string, GenericArray<string>> (str_hash, str_equal);
        private HashTable<string, GenericArray<string>> seen = new HashTable<string, GenericArray<string>> (str_hash, str_equal);
        private HashTable<string, Checkout> checkouts = new HashTable<string, Checkout> (str_hash, str_equal);
        private HashTable<string, Route> routes = new HashTable<string, Route> (str_hash, str_equal);
        private HashTable<string, string> settings = new HashTable<string, string> (str_hash, str_equal);
        private HashTable<string, Instructions.Level> levels = new HashTable<string, Instructions.Level> (str_hash, str_equal);

        public Store (string path) {
            Object (path: path);
        }

        private FileMonitor? monitor = null;

        construct {
            load ();
        }

        /* Each file has one writer: the window writes what is followed, each indicator its own state. The readers
         * watch, so that a choice made in the window shows at once. */
        public void watch () {
            try {
                monitor = File.new_for_path (path).monitor_file (FileMonitorFlags.WATCH_MOVES);
                monitor.changed.connect ((file, other, event) => {
                    if (event == CHANGES_DONE_HINT || event == RENAMED || event == MOVED_IN || event == CREATED) {
                        reload ();
                    }
                });
            } catch (IOError e) {
                warning ("Cannot watch %s: %s", path, e.message);
            }
        }

        public void reload () {
            follows.remove_all ();
            dismissed.remove_all ();
            seen.remove_all ();
            checkouts.remove_all ();
            routes.remove_all ();
            settings.remove_all ();
            levels.remove_all ();
            load ();
            changed ();
        }

        /* Keys compare without case, as both services do */
        private static string fold (string key) {
            return key.down ();
        }

        private unowned GenericSet<string> follow_set (Service service) {
            var name = service.to_key ();
            if (!follows.contains (name)) {
                follows[name] = new GenericSet<string> (str_hash, str_equal);
            }
            return follows[name];
        }

        public bool is_following (Service service, string key) {
            return follow_set (service).contains (fold (key));
        }

        /* Whether a repository is shown: it, or anything it belongs to, is followed */
        public bool covers (Service service, string repo) {
            var parts = fold (repo).split ("/");
            var prefix = "";
            foreach (unowned var part in parts) {
                prefix = prefix == "" ? part : prefix + "/" + part;
                if (follow_set (service).contains (prefix)) {
                    return true;
                }
            }
            return false;
        }

        public string[] followed (Service service) {
            string[] result = {};
            follow_set (service).foreach ((key) => result += key);
            return result;
        }

        public void set_following (Service service, string key, bool following) {
            if (following) {
                follow_set (service).add (fold (key));
            } else {
                follow_set (service).remove (fold (key));
            }
            save ();
        }

        private unowned GenericArray<string> list (HashTable<string, GenericArray<string>> table, string name) {
            if (!table.contains (name)) {
                table[name] = new GenericArray<string> ();
            }
            return table[name];
        }

        public bool is_dismissed (Service service, string id) {
            return list (dismissed, service.to_key ()).find_with_equal_func (id, str_equal);
        }

        public void dismiss (Service service, string id) {
            remember (list (dismissed, service.to_key ()), id);
            save ();
        }

        /* The ids not announced before, which are then remembered. Nothing is new the first time. */
        public string[] unseen (Service service, string[] ids) {
            var name = service.to_key ();
            var first = !seen.contains (name);
            unowned var known = list (seen, name);
            string[] fresh = {};
            foreach (unowned var id in ids) {
                if (!known.find_with_equal_func (id, str_equal)) {
                    remember (known, id);
                    if (!first) {
                        fresh += id;
                    }
                }
            }
            save ();
            return fresh;
        }

        private void remember (GenericArray<string> ids, string id) {
            if (!ids.find_with_equal_func (id, str_equal)) {
                ids.add (id);
            }
            while (ids.length > REMEMBERED) {
                ids.remove_index (0);
            }
        }

        public Checkout? checkout (Service service, string repo) {
            return checkouts[service.to_key () + ":" + fold (repo)];
        }

        public void set_checkout (Service service, string repo, Checkout? checkout) {
            var key = service.to_key () + ":" + fold (repo);
            if (checkout == null) {
                checkouts.remove (key);
            } else {
                checkouts[key] = checkout;
            }
            save ();
        }

        public Route? route (string organization) {
            return routes[fold (organization)];
        }

        public void set_route (string organization, Route route) {
            routes[fold (organization)] = route;
            save ();
        }

        public string setting (string name, string fallback = "") {
            return settings.contains (name) ? settings[name] : fallback;
        }

        public void set_setting (string name, string value) {
            settings[name] = value;
            save ();
        }

        /* The instructions for everything are the same on both services */
        private static string scope_key (Service service, string scope) {
            return scope == "" ? "" : service.to_key () + ":" + fold (scope);
        }

        public Instructions.Level instructions (Service service, string scope) {
            return levels[scope_key (service, scope)] ?? new Instructions.Level ();
        }

        public void set_instructions (Service service, string scope, Instructions.Level level) {
            var key = scope_key (service, scope);
            if (level.is_empty ()) {
                levels.remove (key);
            } else {
                levels[key] = level;
            }
            save ();
        }

        private void load () {
            string text;
            try {
                FileUtils.get_contents (path, out text);
                var root = Data.object (Data.parse (text));
                load_lists (Data.child (root, "follows"), (name, values) => {
                    var set = new GenericSet<string> (str_hash, str_equal);
                    foreach (unowned var value in values) {
                        set.add (value);
                    }
                    follows[name] = set;
                });
                load_lists (Data.child (root, "dismissed"), (name, values) => {
                    foreach (unowned var value in values) {
                        list (dismissed, name).add (value);
                    }
                });
                load_lists (Data.child (root, "seen"), (name, values) => {
                    list (seen, name);
                    foreach (unowned var value in values) {
                        list (seen, name).add (value);
                    }
                });
                var folders = Data.child (root, "checkouts");
                if (folders != null) {
                    folders.foreach_member ((object, name, node) => {
                        var entry = Data.object (node);
                        checkouts[name] = new Checkout () {
                            access_path = Data.text (entry, "access"), real_path = Data.text (entry, "real")
                        };
                    });
                }
                var ways = Data.child (root, "routes");
                if (ways != null) {
                    ways.foreach_member ((object, name, node) => {
                        var entry = Data.object (node);
                        routes[name] = new Route () {
                            account = Data.text (entry, "account"), tenant = Data.text (entry, "tenant")
                        };
                    });
                }
                var told = Data.child (root, "instructions");
                if (told != null) {
                    told.foreach_member ((object, name, node) => {
                        var entry = Data.object (node);
                        levels[name] = new Instructions.Level () {
                            text = Data.text (entry, "text"), replace = Data.flag (entry, "replace"),
                            agent = Data.text (entry, "agent"),
                            model = Data.text (entry, "model")
                        };
                    });
                }
                var values = Data.child (root, "settings");
                if (values != null) {
                    values.foreach_member ((object, name, node) => settings[name] = Data.text (object, name));
                }
            } catch (FileError.NOENT e) {
                // Nothing chosen yet
            } catch (Error e) {
                warning ("Could not read %s: %s", path, e.message);
                // Kept, so that what was chosen is not lost when this is saved over
                FileUtils.rename (path, path + ".unreadable");
            }
        }

        private delegate void Lists (string name, string[] values);

        private void load_lists (Json.Object? from, Lists take) {
            if (from == null) {
                return;
            }
            foreach (unowned var name in from.get_members ()) {
                var array = Data.array (from, name);
                string[] values = {};
                for (uint i = 0; i < array.get_length (); i++) {
                    var value = array.get_element (i);
                    if (value.get_value_type () == typeof (string)) {
                        values += value.get_string ();
                    }
                }
                take (name, values);
            }
        }

        public void save () {
            var builder = new Json.Builder ();
            builder.begin_object ();

            builder.set_member_name ("follows").begin_object ();
            follows.foreach ((name, members) => {
                builder.set_member_name (name).begin_array ();
                members.foreach ((key) => builder.add_string_value (key));
                builder.end_array ();
            });
            builder.end_object ();

            save_lists (builder, "dismissed", dismissed);
            save_lists (builder, "seen", seen);

            builder.set_member_name ("checkouts").begin_object ();
            checkouts.foreach ((name, checkout) => {
                builder.set_member_name (name).begin_object ();
                builder.set_member_name ("access").add_string_value (checkout.access_path);
                builder.set_member_name ("real").add_string_value (checkout.real_path);
                builder.end_object ();
            });
            builder.end_object ();

            builder.set_member_name ("routes").begin_object ();
            routes.foreach ((name, route) => {
                builder.set_member_name (name).begin_object ();
                builder.set_member_name ("account").add_string_value (route.account);
                builder.set_member_name ("tenant").add_string_value (route.tenant);
                builder.end_object ();
            });
            builder.end_object ();

            builder.set_member_name ("instructions").begin_object ();
            levels.foreach ((name, level) => {
                builder.set_member_name (name).begin_object ();
                builder.set_member_name ("text").add_string_value (level.text);
                builder.set_member_name ("replace").add_boolean_value (level.replace);
                builder.set_member_name ("agent").add_string_value (level.agent);
                builder.set_member_name ("model").add_string_value (level.model);
                builder.end_object ();
            });
            builder.end_object ();

            builder.set_member_name ("settings").begin_object ();
            settings.foreach ((name, value) => builder.set_member_name (name).add_string_value (value));
            builder.end_object ();

            builder.end_object ();

            var generator = new Json.Generator () {
                root = builder.get_root (),
                pretty = true
            };
            try {
                DirUtils.create_with_parents (Path.get_dirname (path), 0700);
                FileUtils.set_contents_full (path, generator.to_data (null), -1, FileSetContentsFlags.CONSISTENT, 0600);
            } catch (FileError e) {
                warning ("Could not save %s: %s", path, e.message);
            }
            changed ();
        }

        private void save_lists (Json.Builder builder, string member, HashTable<string, GenericArray<string>> table) {
            builder.set_member_name (member).begin_object ();
            table.foreach ((name, values) => {
                builder.set_member_name (name).begin_array ();
                foreach (unowned var value in values.data) {
                    builder.add_string_value (value);
                }
                builder.end_array ();
            });
            builder.end_object ();
        }
    }
}
