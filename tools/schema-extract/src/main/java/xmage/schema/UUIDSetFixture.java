package xmage.schema;

import java.io.ObjectOutputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.LinkedHashSet;
import java.util.UUID;

/** Emits a stock JDK LinkedHashSet<UUID> stream for Rust wire compatibility tests. */
public final class UUIDSetFixture {
    private UUIDSetFixture() {
    }

    public static void main(String[] args) throws Exception {
        if (args.length != 1) {
            throw new IllegalArgumentException("usage: UUIDSetFixture <output-file>");
        }

        LinkedHashSet<UUID> values = new LinkedHashSet<>();
        values.add(UUID.fromString("12345678-9abc-def0-0fed-cba987654321"));
        values.add(UUID.fromString("11112222-3333-4444-5555-666677778888"));

        try (ObjectOutputStream output = new ObjectOutputStream(Files.newOutputStream(Path.of(args[0])))) {
            output.writeObject(values);
        }
    }
}
