package xmage.schema;

import java.io.Externalizable;
import java.io.File;
import java.io.ObjectInputStream;
import java.io.ObjectOutputStream;
import java.io.ObjectStreamClass;
import java.io.ObjectStreamField;
import java.lang.reflect.Field;
import java.lang.reflect.GenericArrayType;
import java.lang.reflect.Method;
import java.lang.reflect.Modifier;
import java.lang.reflect.ParameterizedType;
import java.lang.reflect.Type;
import java.lang.reflect.TypeVariable;
import java.lang.reflect.WildcardType;
import java.net.URL;
import java.net.URLClassLoader;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.security.MessageDigest;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.Comparator;
import java.util.Deque;
import java.util.Enumeration;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.TreeMap;
import java.util.TreeSet;
import java.util.jar.JarEntry;
import java.util.jar.JarFile;

/**
 * Extracts the serialization and RPC schema from one XMage server distribution.
 * Java ObjectStreamClass is the source of wire descriptors, as it is for
 * ObjectOutputStream itself. The output is deterministic for fixed jars/JDK.
 *
 * Usage: java -jar xmage-schema-extract.jar <server-lib-directory> <output.json>
 */
public final class SchemaExtract {
    private static final String[] MAGE_ROOTS = {
        "mage.interfaces.MageServer",
        "mage.interfaces.callback.ClientCallback",
        "mage.interfaces.callback.ClientCallbackMethod",
        "mage.MageException",
        "mage.game.GameException",
        "mage.utils.MageVersion",
        "mage.players.net.UserData",
        "mage.remote.traffic.ZippedObjectImpl",
        "org.jboss.remoting.InvocationRequest",
        "org.jboss.remoting.InvocationResponse",
        "org.jboss.remoting.InvokerLocator",
        "org.jboss.remoting.invocation.RemoteInvocation",
        "org.jboss.remoting.invocation.NameBasedInvocation",
        "org.jboss.remoting.invocation.InternalInvocation",
        "org.jboss.remoting.invocation.OnewayInvocation",
        "org.jboss.remoting.callback.Callback"
    };

    private static final String[] JDK_ROOTS = {
        "java.lang.Boolean", "java.lang.Byte", "java.lang.Short", "java.lang.Integer",
        "java.lang.Long", "java.lang.Float", "java.lang.Double", "java.lang.Number",
        "java.lang.Character", "java.lang.Enum", "java.lang.Throwable",
        "java.lang.Exception", "java.lang.RuntimeException", "java.lang.StackTraceElement",
        "java.util.ArrayList", "java.util.LinkedList", "java.util.HashMap",
        "java.util.LinkedHashMap", "java.util.TreeMap", "java.util.Hashtable",
        "java.util.HashSet", "java.util.LinkedHashSet", "java.util.TreeSet",
        "java.util.UUID", "java.util.Date", "java.util.Properties", "java.util.EnumMap",
        "java.util.EnumSet", "java.util.RegularEnumSet", "java.util.Collections$UnmodifiableList",
        "java.util.Collections$UnmodifiableRandomAccessList",
        "java.util.Collections$UnmodifiableCollection", "java.util.Collections$UnmodifiableSet",
        "java.util.Collections$UnmodifiableMap", "java.util.Collections$SynchronizedList",
        "java.util.Collections$SynchronizedRandomAccessList",
        "java.util.Collections$SynchronizedCollection", "java.util.Collections$EmptyList",
        "java.util.Collections$EmptyMap", "java.util.Collections$EmptySet",
        "java.util.Collections$SingletonList", "java.util.Arrays$ArrayList",
        "java.util.concurrent.ConcurrentHashMap",
        "java.util.concurrent.ConcurrentHashMap$Segment",
        "java.util.concurrent.CopyOnWriteArrayList",
        "java.util.concurrent.ConcurrentLinkedQueue", "java.net.InetAddress",
        "java.net.Inet4Address", "java.io.IOException"
    };

    // The stock Java CallbackClientImpl casts these callback payloads to these DTOs.
    // Unknown payload shapes stay represented by the generic Java object graph.
    private static final Map<String, String> CALLBACK_DATA = new LinkedHashMap<>();

    static {
        String table = "mage.view.TableClientMessage";
        String game = "mage.view.GameClientMessage";
        for (String name : new String[] {
            "START_GAME", "START_TOURNAMENT", "SHOW_TOURNAMENT", "WATCHGAME",
            "JOINED_TABLE", "SIDEBOARD", "VIEW_LIMITED_DECK", "VIEW_SIDEBOARD",
            "CONSTRUCT", "START_DRAFT"
        }) CALLBACK_DATA.put(name, table);

        for (String name : new String[] {
            "GAME_OVER", "GAME_ASK", "GAME_TARGET", "GAME_SELECT", "GAME_CHOOSE_PILE",
            "GAME_CHOOSE_CHOICE", "GAME_PLAY_MANA", "GAME_PLAY_XMANA",
            "GAME_GET_AMOUNT", "GAME_GET_MULTI_AMOUNT", "GAME_UPDATE_AND_INFORM",
            "GAME_INFORM_PERSONAL"
        }) CALLBACK_DATA.put(name, game);

        CALLBACK_DATA.put("CHATMESSAGE", "mage.view.ChatMessage");
        CALLBACK_DATA.put("SERVER_MESSAGE", "mage.view.ChatMessage");
        CALLBACK_DATA.put("GAME_INIT", "mage.view.GameView");
        CALLBACK_DATA.put("GAME_UPDATE", "mage.view.GameView");
        CALLBACK_DATA.put("REPLAY_INIT", "mage.view.GameView");
        CALLBACK_DATA.put("REPLAY_UPDATE", "mage.view.GameView");
        CALLBACK_DATA.put("REPLAY_DONE", "java.lang.String");
        CALLBACK_DATA.put("GAME_ERROR", "java.lang.String");
        CALLBACK_DATA.put("SHOW_USERMESSAGE", "java.util.List<java.lang.String>");
        CALLBACK_DATA.put("GAME_CHOOSE_ABILITY", "mage.view.AbilityPickerView");
        CALLBACK_DATA.put("END_GAME_INFO", "mage.view.GameEndView");
        CALLBACK_DATA.put("DRAFT_INIT", "mage.view.DraftClientMessage");
        CALLBACK_DATA.put("DRAFT_PICK", "mage.view.DraftClientMessage");
        CALLBACK_DATA.put("DRAFT_UPDATE", "mage.view.DraftClientMessage");
        CALLBACK_DATA.put("USER_REQUEST_DIALOG", "mage.view.UserRequestMessage");
    }

    private static final Set<String> NO_IMPLEMENTATION_EXPANSION = Set.of(
        "mage.MageObject", "mage.game.Game", "mage.players.Player",
        "mage.cards.Card", "mage.abilities.Ability",
        "mage.abilities.effects.Effect", "mage.target.Target"
    );

    private final ClassLoader loader;
    private final TreeSet<String> mageClassIndex = new TreeSet<>();
    private final TreeMap<String, Map<String, Object>> classes = new TreeMap<>();
    private final TreeMap<String, String> skipped = new TreeMap<>();
    private final TreeMap<String, String> errors = new TreeMap<>();
    private final Deque<String> queue = new ArrayDeque<>();
    private final Set<String> queued = new HashSet<>();

    private SchemaExtract(ClassLoader loader) {
        this.loader = loader;
    }

    public static void main(String[] args) throws Exception {
        if (args.length < 2 || args.length > 3) {
            System.err.println(
                "usage: java -jar xmage-schema-extract.jar <server-lib-directory> <output.json> [pinned-xmage-version]");
            System.exit(2);
        }
        File libDirectory = new File(args[0]);
        File[] jars = libDirectory.listFiles((directory, name) -> name.endsWith(".jar"));
        if (jars == null || jars.length == 0) {
            throw new IllegalArgumentException("No .jar files found in " + libDirectory);
        }
        Arrays.sort(jars, Comparator.comparing(File::getName));

        URL[] urls = new URL[jars.length];
        for (int i = 0; i < jars.length; i++) urls[i] = jars[i].toURI().toURL();

        try (URLClassLoader classLoader =
                 new URLClassLoader(urls, ClassLoader.getPlatformClassLoader())) {
            SchemaExtract extractor = new SchemaExtract(classLoader);
            String pinnedVersion = args.length == 3 && !args[2].isBlank() ? args[2] : null;
            Map<String, Object> schema = extractor.extract(jars, pinnedVersion);

            File output = new File(args[1]);
            File parent = output.getAbsoluteFile().getParentFile();
            if (parent != null) Files.createDirectories(parent.toPath());
            Files.writeString(output.toPath(), Json.stringify(schema) + "\n", StandardCharsets.UTF_8);

            System.out.printf(
                "Wrote %s: %d classes, %d MageServer methods, %d callbacks, %d extraction errors%n",
                output, extractor.classes.size(),
                ((List<?>) schema.get("mageServer")).size(),
                ((List<?>) schema.get("callbackMethods")).size(),
                extractor.errors.size()
            );
            for (Map.Entry<String, String> error : extractor.errors.entrySet()) {
                System.out.println("  error: " + error.getKey() + ": " + error.getValue());
            }
        }
    }

    private Map<String, Object> extract(File[] jars, String pinnedVersion) throws Exception {
        List<String> generatedFrom = new ArrayList<>();
        Map<String, String> jarDigests = new TreeMap<>();
        String mageVersion = pinnedVersion;
        List<File> mageJars = new ArrayList<>();

        for (File jar : jars) {
            String name = jar.getName();
            jarDigests.put(name, sha256(jar));
            if (name.startsWith("mage-common-") || name.startsWith("mage-")) {
                generatedFrom.add(name);
                if (mageVersion == null) mageVersion = versionFromJar(name);
                if (!name.startsWith("mage-player-ai-") && !name.startsWith("mage-sets-")) {
                    mageJars.add(jar);
                }
            } else if (name.startsWith("jboss-remoting-")
                    || name.startsWith("jboss-serialization-")) {
                generatedFrom.add(name);
            }
        }
        generatedFrom.add("JDK " + System.getProperty("java.version"));

        indexMageClasses(mageJars);
        for (String root : MAGE_ROOTS) enqueue(root);
        for (String root : JDK_ROOTS) enqueue(root);
        enqueueViewClasses(mageJars);
        for (String payload : CALLBACK_DATA.values()) enqueueGenericName(payload);

        List<Map<String, Object>> serverMethods = extractMageServerMethods();
        List<Map<String, Object>> callbacks = extractCallbackMethods();
        drain();

        Map<String, Object> schema = new LinkedHashMap<>();
        schema.put("schemaVersion", 1);
        schema.put("generatedFrom", generatedFrom);
        schema.put("mageVersion", mageVersion);
        schema.put("jdkVersion", System.getProperty("java.version"));
        schema.put("jarSha256", jarDigests);
        schema.put("classCount", classes.size());
        schema.put("classes", new ArrayList<>(classes.values()));
        schema.put("mageServer", serverMethods);
        schema.put("callbackMethods", callbacks);
        schema.put("skipped", skipped);
        schema.put("errors", errors);
        return schema;
    }

    private static String versionFromJar(String name) {
        String prefix;
        if (name.startsWith("mage-common-")) {
            prefix = "mage-common-";
        } else if (name.startsWith("mage-server-")) {
            prefix = "mage-server-";
        } else {
            return null;
        }
        return name.endsWith(".jar")
            ? name.substring(prefix.length(), name.length() - 4) : null;
    }

    private void indexMageClasses(List<File> jars) throws Exception {
        for (File jar : jars) {
            try (JarFile archive = new JarFile(jar)) {
                Enumeration<JarEntry> entries = archive.entries();
                while (entries.hasMoreElements()) {
                    String name = entries.nextElement().getName();
                    if (name.startsWith("mage/") && name.endsWith(".class")
                            && !name.endsWith("module-info.class")) {
                        mageClassIndex.add(name.substring(0, name.length() - 6).replace('/', '.'));
                    }
                }
            }
        }
    }

    private void enqueueViewClasses(List<File> jars) throws Exception {
        for (File jar : jars) {
            try (JarFile archive = new JarFile(jar)) {
                List<String> names = new ArrayList<>();
                Enumeration<JarEntry> entries = archive.entries();
                while (entries.hasMoreElements()) {
                    String name = entries.nextElement().getName();
                    if (name.startsWith("mage/view/") && name.endsWith(".class")
                            && !name.endsWith("module-info.class")) {
                        names.add(name.substring(0, name.length() - 6).replace('/', '.'));
                    }
                }
                Collections.sort(names);
                names.forEach(this::enqueue);
            }
        }
    }

    private List<Map<String, Object>> extractMageServerMethods() throws Exception {
        Class<?> server = Class.forName("mage.interfaces.MageServer", false, loader);
        Method[] methods = server.getMethods();
        Arrays.sort(methods, Comparator.comparing(Method::getName)
            .thenComparing(method -> Arrays.toString(method.getParameterTypes())));

        List<Map<String, Object>> result = new ArrayList<>();
        for (Method method : methods) {
            if (Modifier.isStatic(method.getModifiers())) continue;
            Map<String, Object> item = new LinkedHashMap<>();
            item.put("name", method.getName());
            item.put("declaringClass", method.getDeclaringClass().getName());

            List<Map<String, Object>> parameters = new ArrayList<>();
            Type[] genericParameters = method.getGenericParameterTypes();
            Class<?>[] rawParameters = method.getParameterTypes();
            for (int i = 0; i < rawParameters.length; i++) {
                Map<String, Object> parameter = new LinkedHashMap<>();
                parameter.put("type", rawParameters[i].getName());
                parameter.put("generic", genericParameters[i].getTypeName());
                parameters.add(parameter);
                visitType(genericParameters[i]);
            }
            item.put("params", parameters);
            item.put("returns", method.getReturnType().getName());
            item.put("returnsGeneric", method.getGenericReturnType().getTypeName());
            visitType(method.getGenericReturnType());

            List<String> thrown = new ArrayList<>();
            for (Class<?> exception : method.getExceptionTypes()) {
                thrown.add(exception.getName());
                enqueue(exception.getName());
            }
            item.put("throws", thrown);
            result.add(item);
        }
        return result;
    }

    private List<Map<String, Object>> extractCallbackMethods() throws Exception {
        Class<?> callbackType = Class.forName(
            "mage.interfaces.callback.ClientCallbackMethod", false, loader);
        Map<String, String[]> arguments = callbackConstructorArgs(callbackType);
        List<Map<String, Object>> result = new ArrayList<>();
        Object[] constants = callbackType.getEnumConstants();
        if (constants == null) throw new IllegalStateException("ClientCallbackMethod is not an enum");

        for (Object constant : constants) {
            String name = ((Enum<?>) constant).name();
            String[] args = arguments.get(name);
            Map<String, Object> item = new LinkedHashMap<>();
            item.put("name", name);
            item.put("type", args == null ? null : args[0]);
            item.put("code", args == null ? null : args[1]);
            item.put("dataClass", CALLBACK_DATA.get(name));
            result.add(item);
        }
        return result;
    }

    private Map<String, String[]> callbackConstructorArgs(Class<?> callbackType) {
        Map<String, String[]> result = new HashMap<>();
        try {
            Class<?> initialized = Class.forName(callbackType.getName(), true, loader);
            Field type = initialized.getDeclaredField("type");
            Field code = initialized.getDeclaredField("code");
            type.setAccessible(true);
            code.setAccessible(true);
            for (Object constant : initialized.getEnumConstants()) {
                Object rawType = type.get(constant);
                Object rawCode = code.get(constant);
                result.put(((Enum<?>) constant).name(), new String[] {
                    rawType == null ? null : ((Enum<?>) rawType).name(),
                    rawCode == null ? null : rawCode.toString()
                });
            }
        } catch (Throwable error) {
            errors.put("mage.interfaces.callback.ClientCallbackMethod#constructor", error.toString());
        }
        return result;
    }

    private void enqueueGenericName(String genericName) {
        if (genericName == null) return;
        String name = genericName;
        int genericStart = name.indexOf('<');
        if (genericStart >= 0) name = name.substring(0, genericStart);
        while (name.endsWith("[]")) name = name.substring(0, name.length() - 2);
        if (!isPrimitiveName(name) && !name.equals("?")) enqueue(name);
    }

    private static boolean isPrimitiveName(String name) {
        return Set.of("boolean", "byte", "char", "short", "int", "long",
            "float", "double", "void").contains(name);
    }

    private void enqueue(String name) {
        if (name != null && queued.add(name)) queue.addLast(name);
    }

    private void visitType(Type type) {
        if (type instanceof Class<?> clazz) {
            while (clazz.isArray()) clazz = clazz.getComponentType();
            if (!clazz.isPrimitive()) enqueue(clazz.getName());
        } else if (type instanceof ParameterizedType parameterized) {
            visitType(parameterized.getRawType());
            for (Type argument : parameterized.getActualTypeArguments()) visitType(argument);
        } else if (type instanceof GenericArrayType array) {
            visitType(array.getGenericComponentType());
        } else if (type instanceof WildcardType wildcard) {
            for (Type bound : wildcard.getUpperBounds()) visitType(bound);
            for (Type bound : wildcard.getLowerBounds()) visitType(bound);
        } else if (type instanceof TypeVariable<?>) {
            // Type variable bounds usually add noise, often just Object.
        }
    }

    private void drain() {
        while (!queue.isEmpty()) {
            String name = queue.removeFirst();
            try {
                extractClass(name);
            } catch (Throwable error) {
                errors.put(name, error.toString());
            }
        }
    }

    private void extractClass(String name) throws Exception {
        Class<?> type = Class.forName(name, false, loader);
        if (type.isPrimitive()) return;
        if (type.isArray()) {
            extractArray(type);
            return;
        }

        if (type.isInterface() || Modifier.isAbstract(type.getModifiers())) {
            expandViewImplementations(type);
        }
        if (type.isInterface()) {
            skipped.put(name, "interface");
            return;
        }
        if (!java.io.Serializable.class.isAssignableFrom(type)) {
            skipped.put(name, "not-serializable");
            return;
        }
        if (!type.isEnum() && type.getSuperclass() != null && type.getSuperclass().isEnum()) {
            enqueue(type.getSuperclass().getName());
            return;
        }

        ObjectStreamClass descriptor = ObjectStreamClass.lookupAny(type);
        Map<String, Object> item = new LinkedHashMap<>();
        item.put("name", descriptor.getName());
        item.put("suid", descriptor.getSerialVersionUID());

        boolean externalizable = Externalizable.class.isAssignableFrom(type);
        boolean enumType = Enum.class.isAssignableFrom(type);
        boolean writeObject = hasPrivateMethod(type, "writeObject", ObjectOutputStream.class);
        boolean readObject = hasPrivateMethod(type, "readObject", ObjectInputStream.class);
        int flags = enumType ? 0x12 : externalizable ? 0x0c : 0x02 | (writeObject ? 0x01 : 0);
        item.put("flags", flags);

        Class<?> parent = type.getSuperclass();
        String parentName = null;
        if (parent != null && java.io.Serializable.class.isAssignableFrom(parent)) {
            parentName = parent.getName();
            enqueue(parentName);
        }
        item.put("super", parentName);
        item.put("genericSuper",
            type.getGenericSuperclass() == null ? null : type.getGenericSuperclass().getTypeName());
        if (type.getGenericSuperclass() != null) visitType(type.getGenericSuperclass());
        item.put("abstract", Modifier.isAbstract(type.getModifiers()));
        item.put("enum", enumType);
        item.put("externalizable", externalizable);
        item.put("array", false);

        List<Map<String, Object>> fields = new ArrayList<>();
        for (ObjectStreamField serialField : descriptor.getFields()) {
            Map<String, Object> field = new LinkedHashMap<>();
            field.put("name", serialField.getName());
            field.put("code", String.valueOf(serialField.getTypeCode()));
            field.put("sig", serialField.getTypeString());

            String generic = null;
            try {
                Field declared = type.getDeclaredField(serialField.getName());
                generic = declared.getGenericType().getTypeName();
                visitType(declared.getGenericType());
            } catch (NoSuchFieldException missingBackingField) {
                Class<?> fieldType = serialField.getType();
                if (fieldType != null) {
                    generic = fieldType.getTypeName();
                    visitType(fieldType);
                }
            }
            field.put("generic", generic);
            fields.add(field);

            if (serialField.getTypeString() != null && serialField.getTypeString().startsWith("[")) {
                enqueue(serialField.getTypeString().replace('/', '.'));
            }
        }
        item.put("fields", fields);

        if (enumType) {
            List<String> constants = new ArrayList<>();
            for (Field field : type.getDeclaredFields()) {
                if (field.isEnumConstant()) constants.add(field.getName());
            }
            item.put("enumConstants", constants);
        } else {
            item.put("enumConstants", null);
        }

        item.put("hasWriteObject", writeObject);
        item.put("hasReadObject", readObject);
        item.put("hasWriteReplace", hasInheritableNoArgMethod(type, "writeReplace"));
        item.put("hasReadResolve", hasInheritableNoArgMethod(type, "readResolve"));
        classes.put(descriptor.getName(), item);
    }

    private void extractArray(Class<?> arrayType) {
        ObjectStreamClass descriptor = ObjectStreamClass.lookupAny(arrayType);
        Map<String, Object> item = new LinkedHashMap<>();
        item.put("name", descriptor.getName());
        item.put("suid", descriptor.getSerialVersionUID());
        item.put("flags", 0x02);
        item.put("super", null);
        item.put("genericSuper", null);
        item.put("abstract", false);
        item.put("enum", false);
        item.put("externalizable", false);
        item.put("array", true);
        item.put("fields", List.of());
        item.put("enumConstants", null);
        item.put("hasWriteObject", false);
        item.put("hasReadObject", false);
        item.put("hasWriteReplace", false);
        item.put("hasReadResolve", false);
        classes.put(descriptor.getName(), item);

        Class<?> component = arrayType;
        while (component.isArray()) component = component.getComponentType();
        if (!component.isPrimitive()) enqueue(component.getName());
    }

    private void expandViewImplementations(Class<?> requestedType) {
        String name = requestedType.getName();
        if (!name.startsWith("mage.view.") || NO_IMPLEMENTATION_EXPANSION.contains(name)) return;
        String packagePrefix = requestedType.getPackageName() + ".";
        for (String candidate : mageClassIndex) {
            if (!candidate.startsWith(packagePrefix) || candidate.equals(name)) continue;
            try {
                Class<?> implementation = Class.forName(candidate, false, loader);
                if (implementation.isInterface() || Modifier.isAbstract(implementation.getModifiers())
                        || implementation.isAnonymousClass()
                        || !requestedType.isAssignableFrom(implementation)) continue;
                if (java.io.Serializable.class.isAssignableFrom(implementation)) enqueue(candidate);
            } catch (Throwable ignored) {
                // A class that cannot be loaded is recorded if it is reached directly.
            }
        }
    }

    private static boolean hasPrivateMethod(Class<?> type, String name, Class<?> parameter) {
        try {
            Method method = type.getDeclaredMethod(name, parameter);
            return Modifier.isPrivate(method.getModifiers()) && !Modifier.isStatic(method.getModifiers());
        } catch (NoSuchMethodException missing) {
            return false;
        }
    }

    private static boolean hasInheritableNoArgMethod(Class<?> type, String name) {
        Class<?> current = type;
        while (current != null) {
            try {
                Method method = current.getDeclaredMethod(name);
                int modifiers = method.getModifiers();
                if (Modifier.isStatic(modifiers) || Modifier.isAbstract(modifiers)) return false;
                if (current == type || Modifier.isPublic(modifiers) || Modifier.isProtected(modifiers)) return true;
                if (Modifier.isPrivate(modifiers)) return false;
                return Objects.equals(current.getPackageName(), type.getPackageName())
                    && current.getClassLoader() == type.getClassLoader();
            } catch (NoSuchMethodException missing) {
                current = current.getSuperclass();
            }
        }
        return false;
    }

    private static String sha256(File file) throws Exception {
        MessageDigest digest = MessageDigest.getInstance("SHA-256");
        try (var input = Files.newInputStream(file.toPath())) {
            byte[] buffer = new byte[64 * 1024];
            int count;
            while ((count = input.read(buffer)) >= 0) digest.update(buffer, 0, count);
        }
        StringBuilder result = new StringBuilder(64);
        for (byte value : digest.digest()) result.append(String.format("%02x", value & 0xff));
        return result.toString();
    }

    private static final class Json {
        static String stringify(Object value) {
            StringBuilder output = new StringBuilder(64 * 1024);
            write(output, value, 0);
            return output.toString();
        }

        private static void write(StringBuilder output, Object value, int depth) {
            if (value == null) output.append("null");
            else if (value instanceof String text) writeString(output, text);
            else if (value instanceof Number || value instanceof Boolean) output.append(value);
            else if (value instanceof Map<?, ?> map) writeMap(output, map, depth);
            else if (value instanceof Iterable<?> iterable) writeList(output, iterable, depth);
            else writeString(output, value.toString());
        }

        private static void writeMap(StringBuilder output, Map<?, ?> map, int depth) {
            if (map.isEmpty()) {
                output.append("{}");
                return;
            }
            output.append('{');
            boolean first = true;
            for (Map.Entry<?, ?> entry : map.entrySet()) {
                if (!first) output.append(',');
                first = false;
                newline(output, depth + 1);
                writeString(output, entry.getKey().toString());
                output.append(": ");
                write(output, entry.getValue(), depth + 1);
            }
            newline(output, depth);
            output.append('}');
        }

        private static void writeList(StringBuilder output, Iterable<?> values, int depth) {
            List<Object> items = new ArrayList<>();
            values.forEach(items::add);
            if (items.isEmpty()) {
                output.append("[]");
                return;
            }
            output.append('[');
            boolean first = true;
            for (Object item : items) {
                if (!first) output.append(',');
                first = false;
                newline(output, depth + 1);
                write(output, item, depth + 1);
            }
            newline(output, depth);
            output.append(']');
        }

        private static void newline(StringBuilder output, int depth) {
            output.append('\n').append("  ".repeat(Math.max(0, depth)));
        }

        private static void writeString(StringBuilder output, String value) {
            output.append('"');
            for (int i = 0; i < value.length(); i++) {
                char ch = value.charAt(i);
                switch (ch) {
                    case '"' -> output.append("\\\"");
                    case '\\' -> output.append("\\\\");
                    case '\b' -> output.append("\\b");
                    case '\f' -> output.append("\\f");
                    case '\n' -> output.append("\\n");
                    case '\r' -> output.append("\\r");
                    case '\t' -> output.append("\\t");
                    default -> {
                        if (ch < 0x20) output.append(String.format("\\u%04x", (int) ch));
                        else output.append(ch);
                    }
                }
            }
            output.append('"');
        }
    }
}
