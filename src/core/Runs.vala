/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* Workflow and pipeline runs, and which failures still matter. */
namespace Lookout {
    public enum RunResult {
        RUNNING,
        SUCCEEDED,
        FAILED,
        /* Cancelled, skipped: neither a failure nor a fix */
        OTHER
    }

    public class Run : Object {
        /* Changes when a run is tried again, so that a new failure shows after a dismissal */
        public string id { get; set; default = ""; }
        /* What this run is a run of: the same workflow or pipeline on the same branch */
        public string series { get; set; default = ""; }
        /* Increases with each run of a series */
        public int64 sequence { get; set; default = 0; }
        public RunResult result { get; set; default = RunResult.OTHER; }
        public string name { get; set; default = ""; }
        public string branch { get; set; default = ""; }
        public string repo { get; set; default = ""; }
        public string url { get; set; default = ""; }
        public int64 created { get; set; default = 0; }
    }

    namespace Runs {
        public const int64 FAILURE_WINDOW = 7 * 24 * 60 * 60;

        /* Failures of the last week with no success since in the same series, newest first */
        public Run[] unresolved (Run[] runs, int64 now) {
            var fixed = new HashTable<string, int64?> (str_hash, str_equal);
            foreach (unowned var run in runs) {
                if (run.result == SUCCEEDED && run.series != "") {
                    var best = fixed[run.series];
                    if (best == null || run.sequence > best) {
                        fixed[run.series] = run.sequence;
                    }
                }
            }

            var found = new GenericArray<Run> ();
            foreach (unowned var run in runs) {
                if (run.result != FAILED || now - run.created > FAILURE_WINDOW) {
                    continue;
                }
                var success = run.series != "" ? fixed[run.series] : null;
                if (success == null || success < run.sequence) {
                    found.add (run);
                }
            }
            found.sort ((a, b) => a.created > b.created ? -1 : a.created < b.created ? 1 : 0);
            Run[] result = {};
            foreach (unowned var run in found.data) {
                result += run;
            }
            return result;
        }
    }
}
