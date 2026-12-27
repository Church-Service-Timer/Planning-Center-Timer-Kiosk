package com.paperboypaddy.servicetimer.tv;

import java.nio.file.Files;
import java.nio.file.Path;

public final class CrashFileTest {
    public static void main(String[] args) throws Exception {
        Path root = Files.createTempDirectory("crash-file");
        try {
            CrashFile file = new CrashFile(root.toFile());
            if (file.read() != null) throw new AssertionError("Fresh install");
            file.write(new IllegalStateException("Pastor Example", new RuntimeException("Example Church")));
            String text = file.read();
            if (!text.startsWith("java.lang.IllegalStateException\n")) throw new AssertionError(text);
            if (!text.contains("java.lang.RuntimeException\n") || !text.contains("CrashFileTest.main:")) throw new AssertionError(text);
            if (text.contains("Example")) throw new AssertionError("A message left the app: " + text);
            file.clear();
            if (file.read() != null) throw new AssertionError("Still there");
            file.write(new Error() { @Override public Throwable getCause() { throw new OutOfMemoryError(); } });
        } finally {
            Files.deleteIfExists(root.resolve("crash.txt"));
            Files.delete(root);
        }
    }
}
