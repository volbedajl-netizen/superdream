package org.personal.gameconsole.android;

/** Fractional emulated-frame credit, independent of the device refresh rate. */
final class PlaybackClock {
    private long last;
    private double credit;
    void reset() { last = 0; credit = 0; }
    int due(long nanos, double rate, double speed) {
        if (last == 0) { last = nanos; return 1; }
        double elapsed = Math.max(0, Math.min(0.12, (nanos-last)/1_000_000_000.0));
        last = nanos;
        credit += elapsed * rate * speed;
        int whole = (int)credit;
        credit -= whole; // drop backlog after a stall, retain fractional phase
        return Math.min(8, whole);
    }
}
