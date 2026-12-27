package com.paperboypaddy.servicetimer.tv;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;

/**
 * Keeps where the app last crashed, for a report that someone allowed. Messages
 * stay out, because they can quote data. See docs/REPORTS.md.
 */
final class CrashFile {
    private static boolean watching;
    private final File file;

    CrashFile(File folder) { file = new File(folder, "crash.txt"); }

    synchronized void watch() {
        if (watching) return;
        watching = true;
        Thread.UncaughtExceptionHandler before = Thread.getDefaultUncaughtExceptionHandler();
        Thread.setDefaultUncaughtExceptionHandler((thread, error) -> {
            try { write(error); }
            finally { if (before != null) before.uncaughtException(thread, error); }
        });
    }

    // This runs while the app ends, perhaps without memory. It must never add an
    // error of its own, because Android ends the app only after this.
    void write(Throwable error) {
        try (FileOutputStream out = new FileOutputStream(file)) {
            out.write(describe(error).getBytes(StandardCharsets.UTF_8));
        } catch (Throwable ignored) { }
    }

    static String describe(Throwable error) {
        StringBuilder text = new StringBuilder();
        int causes = 0;
        for (Throwable reason = error; reason != null && causes < 5; reason = reason.getCause(), causes++) {
            text.append(reason.getClass().getName()).append('\n');
            StackTraceElement[] frames = reason.getStackTrace();
            for (int i = 0; i < frames.length && i < 30; i++) {
                text.append(frames[i].getClassName()).append('.').append(frames[i].getMethodName()).append(':').append(frames[i].getLineNumber()).append('\n');
            }
        }
        return text.length() > 8000 ? text.substring(0, 8000) : text.toString();
    }

    String read() {
        try { return file.exists() ? new String(Files.readAllBytes(file.toPath()), StandardCharsets.UTF_8) : null; }
        catch (IOException error) { return null; }
    }

    void clear() { file.delete(); }
}
