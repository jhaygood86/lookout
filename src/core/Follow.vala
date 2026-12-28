/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Justin Haygood
 */

/* Looks for new commits on the pull requests the person reviewed and did not approve. It only reads the reviews: the
 * app, which alone writes them, is told what was found. */
public class Lookout.Follower : Object {
    public signal void moved (Review review, string head);
    /* Merged or closed, so there is nothing more to watch */
    public signal void ended (Review review);

    private bool busy = false;
    /* What was said already, in case the app has not written it down yet */
    private GenericSet<string> told = new GenericSet<string> (str_hash, str_equal);

    public async void check (Reviews reviews, Service service, Host host) {
        if (busy) {
            return;
        }
        busy = true;
        Review[] watched = {};
        foreach (unowned var review in reviews.all.data) {
            if (review.service == service && review.watched ()) {
                watched += review;
            }
        }
        foreach (var review in watched) {
            try {
                var pull = yield host.pull (review.repo, review.number);
                if (!pull.open) {
                    if (told.add (review.id + ":ended")) {
                        ended (review);
                    }
                } else if (pull.head != review.head && pull.head != review.latest_head) {
                    if (told.add (review.id + ":" + pull.head)) {
                        moved (review, pull.head);
                    }
                }
            } catch (Error e) {
                debug ("%s #%lld: %s", review.repo, review.number, e.message);
            }
        }
        busy = false;
    }
}
