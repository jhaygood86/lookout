/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* Reading what a service answered without trusting its shape: a missing or mistyped member is empty. */
namespace Lookout.Data {
    public Json.Node parse (string text) throws Error {
        var parser = new Json.Parser ();
        parser.load_from_data (text);
        var root = parser.steal_root ();
        if (root == null) {
            throw new IOError.INVALID_DATA ("Empty answer");
        }
        return root;
    }

    private Json.Node? member (Json.Object? object, string name) {
        return object != null && object.has_member (name) ? object.get_member (name) : null;
    }

    public Json.Object? object (Json.Node? node) {
        return node != null && node.get_node_type () == Json.NodeType.OBJECT ? node.get_object () : null;
    }

    /* Follows a dotted path of objects */
    public Json.Object? child (Json.Object? from, string path) {
        var at = from;
        foreach (unowned var name in path.split (".")) {
            at = object (member (at, name));
        }
        return at;
    }

    public Json.Array array (Json.Object? from, string name) {
        var node = member (from, name);
        return node != null && node.get_node_type () == Json.NodeType.ARRAY ? node.get_array () : new Json.Array ();
    }

    public Json.Array root_array (Json.Node? node) {
        return node != null && node.get_node_type () == Json.NodeType.ARRAY ? node.get_array () : new Json.Array ();
    }

    public string text (Json.Object? from, string name) {
        var node = member (from, name);
        return node != null && node.get_node_type () == Json.NodeType.VALUE && node.get_value_type () == typeof (string)
            ? node.get_string () : "";
    }

    public int64 number (Json.Object? from, string name) {
        var node = member (from, name);
        return node != null && node.get_node_type () == Json.NodeType.VALUE && node.get_value_type () == typeof (int64)
            ? node.get_int () : 0;
    }

    public bool flag (Json.Object? from, string name) {
        var node = member (from, name);
        return node != null && node.get_node_type () == Json.NodeType.VALUE && node.get_value_type () == typeof (bool)
            && node.get_boolean ();
    }

    public Json.Object[] objects (Json.Array array) {
        Json.Object[] found = {};
        for (uint i = 0; i < array.get_length (); i++) {
            var item = object (array.get_element (i));
            if (item != null) {
                found += item;
            }
        }
        return found;
    }

    /* Seconds since the epoch of an ISO 8601 time, or 0 */
    public int64 time (string iso) {
        var parsed = new DateTime.from_iso8601 (iso, new TimeZone.utc ());
        return parsed != null ? parsed.to_unix () : 0;
    }

    /* "5 min", "2 h", "3 d" */
    public string ago (int64 then, int64 now) {
        var seconds = int64.max (0, now - then);
        if (seconds < 3600) {
            return _("%d min").printf ((int) int64.max (1, seconds / 60));
        }
        if (seconds < 86400) {
            return _("%d h").printf ((int) (seconds / 3600));
        }
        return _("%d d").printf ((int) (seconds / 86400));
    }

    /* Text other people wrote, made safe to show on one line and to hand to an agent */
    public string clean (string text, int most = 200) {
        var result = new StringBuilder ();
        unichar c;
        var count = 0;
        for (var i = 0; text.get_next_char (ref i, out c);) {
            var type = c.type ();
            if (c == '\n' || c == '\t' || c == '\r') {
                c = ' ';
            } else if (c.iscntrl () || type == UnicodeType.FORMAT
                       || type == UnicodeType.LINE_SEPARATOR || type == UnicodeType.PARAGRAPH_SEPARATOR) {
                // Bidirectional overrides among them
                continue;
            }
            if (count++ >= most) {
                result.append ("…");
                break;
            }
            result.append_unichar (c);
        }
        return result.str.strip ();
    }
}
