package org.personal.gameconsole.android;

import android.media.AudioAttributes;
import android.media.AudioFormat;
import android.media.AudioTrack;
import android.os.Process;

/** Single PCM consumer. Detach and join it before resetting the native ring. */
final class AudioOutput {
    private volatile boolean running;
    private Thread worker;
    void start() {
        if (worker != null) return;
        running = true;
        worker = new Thread(this::loop, "ConsoleAudio");
        worker.start();
    }
    void stop() {
        running = false;
        Thread t = worker;
        if (t != null) {
            t.interrupt();
            boolean interrupted = false;
            // Only nonblocking writes occur on this worker. It must finish before
            // the next ROM or a speed transition changes the shared audio ring.
            while (t.isAlive()) {
                try { t.join(); } catch (InterruptedException e) { interrupted = true; }
            }
            if (interrupted) Thread.currentThread().interrupt();
            worker = null;
        }
    }
    private void loop() {
        AudioTrack track = null;
        try {
            Process.setThreadPriority(Process.THREAD_PRIORITY_AUDIO);
            int min = AudioTrack.getMinBufferSize(48000, AudioFormat.CHANNEL_OUT_STEREO, AudioFormat.ENCODING_PCM_16BIT);
            if (min <= 0) return;
            track = new AudioTrack.Builder()
                .setAudioAttributes(new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_GAME)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
                .setAudioFormat(new AudioFormat.Builder().setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(48000).setChannelMask(AudioFormat.CHANNEL_OUT_STEREO).build())
                .setBufferSizeInBytes(Math.max(min, 8192)).setTransferMode(AudioTrack.MODE_STREAM).build();
            if (track.getState() != AudioTrack.STATE_INITIALIZED) return;
            track.play();
            short[] pcm = new short[1920]; // 20 ms of stereo PCM
            while (running) {
                NativeBridge.audio(pcm);
                int written = 0;
                while (running && written < pcm.length) {
                    int n = track.write(pcm, written, pcm.length-written, AudioTrack.WRITE_NON_BLOCKING);
                    if (n < 0) return;
                    if (n == 0) Thread.sleep(3); else written += n;
                }
            }
        } catch (InterruptedException ignored) {
            Thread.currentThread().interrupt();
        } catch (RuntimeException e) {
            android.util.Log.w("ConsoleAudio", "Audio output unavailable", e);
        } finally {
            if (track != null) { try { track.stop(); } catch (RuntimeException ignored) {} track.release(); }
        }
    }
}
