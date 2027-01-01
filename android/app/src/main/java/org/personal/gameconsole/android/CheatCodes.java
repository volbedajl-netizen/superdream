package org.personal.gameconsole.android;

import java.util.Locale;

final class CheatCodes {
    static String normalize(String input, int format) {
        if (format < 0 || format > 3) throw new IllegalArgumentException("Unknown format");
        StringBuilder out = new StringBuilder();
        int count = 0;
        for (String source : input.split("[\\r\\n;]+")) {
            String line = source.replaceAll("\\s", "").toUpperCase(Locale.ROOT);
            if (line.isEmpty()) continue;
            boolean lengthOk = format == 1 ? line.length() == 12 : format == 0 ?
                    (line.length() == 12 || line.length() == 16) : line.length() == 16;
            if (!lengthOk || !line.matches("[0-9A-F]+"))
                throw new IllegalArgumentException("Enter 12 hex digits for CodeBreaker or 16 for GameShark / Action Replay, one code per line.");
            if (++count > 64) throw new IllegalArgumentException("Maximum 64 lines per group.");
            if (out.length() > 0) out.append('\n');
            out.append(line, 0, 8).append(' ').append(line.substring(8));
        }
        if (count == 0) throw new IllegalArgumentException("Enter at least one cheat code.");
        return out.toString();
    }
    private CheatCodes() {}
}
