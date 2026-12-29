import java.io.ByteArrayOutputStream;
import java.io.ObjectOutputStream;
import java.io.Serializable;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.Date;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.TimeUnit;

/**
 * Emits Java Object Serialization golden fixtures.
 *
 * Run from the repository root:
 *   javac -d /tmp/xmage-fixtures rust/crates/xmage-java-ser/tests/java/Fixtures.java
 *   java -cp /tmp/xmage-fixtures Fixtures /tmp/xmage-fixtures > /tmp/golden.hex
 *   diff -u rust/crates/xmage-java-ser/tests/data/golden.hex /tmp/golden.hex
 *
 * Also writes raw .ser files into the output directory. The checked-in hex
 * corpus is reviewable text and avoids binary-file handling in GitHub tooling.
 * Explicit serialVersionUID values keep custom fixture descriptors stable.
 */
public final class Fixtures {
    private static class Parent implements Serializable {
        private static final long serialVersionUID = 1L;
        int parentNumber;
        String parentText;

        Parent(int number, String text) {
            parentNumber = number;
            parentText = text;
        }
    }

    private static final class Child extends Parent {
        private static final long serialVersionUID = 2L;
        boolean childFlag;

        Child(int number, String text, boolean flag) {
            super(number, text);
            childFlag = flag;
        }
    }

    private static final class Node implements Serializable {
        private static final long serialVersionUID = 3L;
        String name;
        Node next;

        Node(String name) {
            this.name = name;
        }
    }

    private enum Color {
        RED,
        BLUE
    }

    private static Map<String, Object> fixtures() {
        Map<String, Object> values = new java.util.TreeMap<>();
        values.put("integer", Integer.valueOf(42));
        values.put("long", Long.valueOf(1234567890123L));
        values.put("boolean", Boolean.TRUE);
        values.put("string", "h\u00e9llo \u0000 \u20ac \ud83d\ude00");
        values.put(
            "arraylist",
            new ArrayList<>(Arrays.asList("a", Integer.valueOf(1), null, Double.valueOf(2.5d)))
        );

        Map<String, Object> hash = new HashMap<>();
        hash.put("id", new UUID(0x0123456789abcdefL, 0xfedcba9876543210L));
        values.put("hashmap", hash);

        Map<String, Integer> linked = new LinkedHashMap<>();
        linked.put("one", 1);
        linked.put("two", 2);
        values.put("linkedhashmap", linked);

        values.put("date", new Date(1234567890123L));
        values.put("enum", TimeUnit.SECONDS);
        values.put("customenum", Color.RED);
        values.put("intarray", new int[] {1, 2, 3});
        values.put("stringarray", new String[] {"x", "y"});
        values.put("hashset", new HashSet<>(Collections.singleton("only")));

        String shared = new String("shared");
        values.put("sharedrefs", new ArrayList<>(Arrays.asList(shared, shared)));
        values.put("uuid", new UUID(1L, 2L));
        values.put("inheritance", new Child(7, "parent", true));

        Node cycle = new Node("cycle");
        cycle.next = cycle;
        values.put("cycle", cycle);
        return values;
    }

    private static String toHex(byte[] bytes) {
        char[] digits = "0123456789abcdef".toCharArray();
        StringBuilder encoded = new StringBuilder(bytes.length * 2);
        for (byte value : bytes) {
            int unsigned = value & 0xff;
            encoded.append(digits[unsigned >>> 4]);
            encoded.append(digits[unsigned & 0x0f]);
        }
        return encoded.toString();
    }

    public static void main(String[] args) throws Exception {
        if (args.length != 1) {
            throw new IllegalArgumentException("usage: Fixtures <output-directory>");
        }

        Path directory = Paths.get(args[0]);
        Files.createDirectories(directory);

        StringBuilder golden = new StringBuilder();
        int count = 0;
        for (Map.Entry<String, Object> entry : fixtures().entrySet()) {
            ByteArrayOutputStream buffer = new ByteArrayOutputStream();
            try (ObjectOutputStream output = new ObjectOutputStream(buffer)) {
                output.writeObject(entry.getValue());
            }

            byte[] serialized = buffer.toByteArray();
            Files.write(directory.resolve(entry.getKey() + ".ser"), serialized);
            golden
                .append(entry.getKey())
                .append('=')
                .append(toHex(serialized))
                .append('\n');
            count++;
        }

        System.out.print(golden);
        System.err.println("Generated " + count + " JDK serialization fixtures in " + directory);
    }
}
