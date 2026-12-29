# XMage wire-schema extraction

This tool inspects the exact XMage server distribution that the client is
expected to speak. It records Java serialization descriptors using the JDK's
ObjectStreamClass implementation and RPC method signatures by reflecting on
mage.interfaces.MageServer.

## Usage

From the repository root:

    tools/schema-extract/run.sh /path/to/mage-server/lib

Windows:

    tools\\schema-extract\\run.cmd C:\\path\\to\\mage-server\\lib

The default output is schema/xmage-wire.json; pass a second argument to
write somewhere else. Requirements are a JDK 17 or newer and Maven. The XMage
server jars and their runtime dependencies must be in the supplied directory.

The JSON output includes class names, serialVersionUID, serialization flags,
field signatures, enum constants, class hierarchy, custom serialization
markers, all public MageServer method signatures, callback enum values,
callback payload classes curated from the stock client, and SHA-256 hashes of
the input jars.

## Compatibility discipline

- Only generate from the version in rust/upstream-xmage.toml.
- Keep the generated file and its input jar hashes together in reviews.
- Do not reuse a schema from another XMage version because the Java class names
  look similar. A changed serialVersionUID, field signature, superclass or
  method signature can break Java serialization or remote invocation.
- The generic Rust object graph remains the fallback for unknown classes and
  fields; generated metadata must not turn an unknown server object into a
  lossy decode error.

The extractor records all view classes and follows serializable field and RPC
type references. It deliberately does not enumerate the entire Magic rules
engine's concrete class hierarchy. Unknown runtime values remain preserved by
xmage-java-ser.
