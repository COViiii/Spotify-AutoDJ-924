# Empty queue recovery

Run `sh harness/autoplay/run.sh` from the repository root. To repeat the checks in an already booted simulator, pass its UDID in `AUTOPLAY_SIMULATOR_UDID`. The test binary uses synthetic responses, a virtual clock and an in-memory queue. It has no account or network access.

The policy waits eight seconds for normal Autoplay to populate a new queue. While the same eligible track is still playing locally, the adapter reads Spotify’s queue, requests a recommendation, then reads the queue again. Only the first eligible track can be appended, and only if the player, account, occurrence and queue still match. It never starts a radio station or replaces an existing queue.

Tests include late and repeated callbacks, a queue that fills while a request is in flight, a revision change, pause, cancellation, malformed responses, missing candidates and repeated observations. The player harness covers the visible Autoplay switch and reattaching a new session after sign-in.
