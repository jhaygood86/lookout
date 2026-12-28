/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* Running a program and taking what it prints */
namespace Lookout {
    public errordomain CommandError {
        /* It ran and said no; the message is what it printed */
        FAILED
    }

    public class Command : Object {
        /* Added to the program's environment, "NAME=value" */
        private string[] environment = {};

        public void setenv (string name, string value) {
            environment += name + "=" + value;
        }

        public async string run (string[] argv, string? input = null, Cancellable? cancellable = null) throws Error {
            var launcher = new SubprocessLauncher (STDIN_PIPE | STDOUT_PIPE | STDERR_PIPE);
            foreach (unowned var pair in environment) {
                var equals = pair.index_of_char ('=');
                launcher.setenv (pair.substring (0, equals), pair.substring (equals + 1), true);
            }
            var process = launcher.spawnv (argv);
            string? output, errors;
            yield process.communicate_utf8_async (input, cancellable, out output, out errors);
            if (!process.get_successful ()) {
                throw new CommandError.FAILED ("%s", redact ((errors ?? "").strip () != "" ? errors : output ?? ""));
            }
            return output ?? "";
        }

        /* A tool's error can quote what it was given, and it ends up on screen and in the journal */
        public static string redact (string text) {
            try {
                var secrets = /(gh[pousr]_[A-Za-z0-9_]{20,}|github_pat_[A-Za-z0-9_]{20,}|eyJ[A-Za-z0-9_.-]{40,}|(?i)(bearer|token) +[A-Za-z0-9_.-]{20,})/;
                var hidden = secrets.replace (text, -1, 0, "[hidden]");
                return Data.clean (hidden, 400);
            } catch (RegexError e) {
                return "";
            }
        }
    }
}
