package org.personal.gameconsole.android;

final class NativeBridge {
    static { System.loadLibrary("console"); }
    static native boolean recognizes(String path);
    static native int boot(String rom, String save);
    static native void close();
    static native int width();
    static native int height();
    static native double rate();
    static native long frame(int held, int taps, int count, int[] pixels);
    static native byte[] saveState();
    static native boolean restoreState(byte[] state);
    static native byte[] batterySave();
    static native boolean setCheats(String codes, int format);
    static native void audio(short[] interleaved);
    static native void clearAudio();
    private NativeBridge() {}
}
