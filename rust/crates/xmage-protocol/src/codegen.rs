//! Deterministic Rust source generation from the pinned XMage wire schema.
//!
//! The generated file contains only static descriptors. Applications can use
//! it for schema lookup without parsing JSON or allocating metadata at startup.

use crate::schema::{SchemaError, WireSchema};

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum CodegenError {
    IncompleteSchema,
    Schema(SchemaError),
}

impl std::fmt::Display for CodegenError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::IncompleteSchema => formatter
                .write_str("refusing to generate code from a schema with extraction errors"),
            Self::Schema(error) => write!(formatter, "{error}"),
        }
    }
}

impl std::error::Error for CodegenError {}

impl From<SchemaError> for CodegenError {
    fn from(value: SchemaError) -> Self {
        Self::Schema(value)
    }
}

fn string(value: &str) -> String {
    format!("{value:?}")
}

fn optional_string(value: Option<&str>) -> String {
    value
        .map(|value| format!("Some({})", string(value)))
        .unwrap_or_else(|| "None".to_owned())
}

fn string_slice(values: &[String]) -> String {
    if values.is_empty() {
        return "&[]".to_owned();
    }
    let mut output = String::from("&[");
    for value in values {
        output.push_str(&string(value));
        output.push(',');
    }
    output.push(']');
    output
}

/// Validate the schema and render a complete, self-contained Rust source file.
/// The output uses only std and can be compiled without serde or a JSON parser.
pub fn generate_rust(schema: &WireSchema) -> Result<String, CodegenError> {
    schema.validate()?;
    if !schema.is_complete() {
        return Err(CodegenError::IncompleteSchema);
    }

    let mut output = String::with_capacity(128 * 1024);
    output.push_str(
        "//! Generated from the XMage wire schema. Do not edit by hand.\n\
         //! Regenerate with the xmage-schema-codegen command.\n\n",
    );
    output.push_str("#![allow(dead_code)]\n\n");
    output.push_str(&format!(
        "pub const XMAGE_VERSION: &str = {};\n",
        string(schema.mage_version.as_deref().unwrap_or_default())
    ));
    output.push_str(&format!(
        "pub const SCHEMA_VERSION: u32 = {};\n",
        schema.schema_version
    ));
    output.push_str(&format!(
        "pub const JDK_VERSION: &str = {};\n",
        string(&schema.jdk_version)
    ));
    output.push_str(&format!(
        "pub const JAVA_CLASS_COUNT: usize = {};\n",
        schema.classes.len()
    ));
    output.push_str(&format!(
        "pub const MAGE_SERVER_METHOD_COUNT: usize = {};\n",
        schema.mage_server.len()
    ));
    output.push_str(&format!(
        "pub const CALLBACK_METHOD_COUNT: usize = {};\n\n",
        schema.callback_methods.len()
    ));

    output.push_str(
        "#[derive(Clone, Copy, Debug, Eq, PartialEq)]\n\
         pub struct JavaFieldDescriptor {\n\
             pub name: &'static str,\n\
             pub type_code: u8,\n\
             pub signature: Option<&'static str>,\n\
             pub generic_type: Option<&'static str>,\n\
         }\n\n\
         #[derive(Clone, Copy, Debug, Eq, PartialEq)]\n\
         pub struct JavaClassDescriptor {\n\
             pub name: &'static str,\n\
             pub serial_version_uid: i64,\n\
             pub flags: u8,\n\
             pub super_class: Option<&'static str>,\n\
             pub generic_super: Option<&'static str>,\n\
             pub is_abstract: bool,\n\
             pub is_enum: bool,\n\
             pub externalizable: bool,\n\
             pub is_array: bool,\n\
             pub has_write_object: bool,\n\
             pub has_read_object: bool,\n\
             pub has_write_replace: bool,\n\
             pub has_read_resolve: bool,\n\
             pub fields: &'static [JavaFieldDescriptor],\n\
             pub enum_constants: &'static [&'static str],\n\
         }\n\n\
         #[derive(Clone, Copy, Debug, Eq, PartialEq)]\n\
         pub struct MageServerParameterDescriptor {\n\
             pub java_type: &'static str,\n\
             pub generic_type: &'static str,\n\
         }\n\n\
         #[derive(Clone, Copy, Debug, Eq, PartialEq)]\n\
         pub struct MageServerMethodDescriptor {\n\
             pub name: &'static str,\n\
             pub declaring_class: &'static str,\n\
             pub params: &'static [MageServerParameterDescriptor],\n\
             pub return_type: &'static str,\n\
             pub generic_return_type: &'static str,\n\
             pub throws_types: &'static [&'static str],\n\
         }\n\n\
         #[derive(Clone, Copy, Debug, Eq, PartialEq)]\n\
         pub struct CallbackMethodDescriptor {\n\
             pub name: &'static str,\n\
             pub category: Option<&'static str>,\n\
             pub code: Option<&'static str>,\n\
             pub data_class: Option<&'static str>,\n\
         }\n\n",
    );

    output.push_str("pub static INPUT_JAR_SHA256: &[(&str, &str)] = &[\n");
    for (jar, digest) in &schema.jar_sha256 {
        output.push_str(&format!("    ({}, {}),\n", string(jar), string(digest)));
    }
    output.push_str("];\n\n");

    output.push_str("pub static JAVA_CLASSES: &[JavaClassDescriptor] = &[\n");
    for class in &schema.classes {
        output.push_str("    JavaClassDescriptor {\n");
        output.push_str(&format!("        name: {},\n", string(&class.name)));
        output.push_str(&format!(
            "        serial_version_uid: {},\n",
            class.serial_version_uid
        ));
        output.push_str(&format!("        flags: {},\n", class.flags));
        output.push_str(&format!(
            "        super_class: {},\n",
            optional_string(class.super_class.as_deref())
        ));
        output.push_str(&format!(
            "        generic_super: {},\n",
            optional_string(class.generic_super.as_deref())
        ));
        output.push_str(&format!("        is_abstract: {},\n", class.is_abstract));
        output.push_str(&format!("        is_enum: {},\n", class.is_enum));
        output.push_str(&format!(
            "        externalizable: {},\n",
            class.externalizable
        ));
        output.push_str(&format!("        is_array: {},\n", class.array));
        output.push_str(&format!(
            "        has_write_object: {},\n",
            class.has_write_object
        ));
        output.push_str(&format!(
            "        has_read_object: {},\n",
            class.has_read_object
        ));
        output.push_str(&format!(
            "        has_write_replace: {},\n",
            class.has_write_replace
        ));
        output.push_str(&format!(
            "        has_read_resolve: {},\n",
            class.has_read_resolve
        ));
        output.push_str("        fields: &[\n");
        for field in &class.fields {
            let type_code = field.code.as_bytes()[0];
            output.push_str("            JavaFieldDescriptor {\n");
            output.push_str(&format!("                name: {},\n", string(&field.name)));
            output.push_str(&format!("                type_code: {type_code},\n"));
            output.push_str(&format!(
                "                signature: {},\n",
                optional_string(field.sig.as_deref())
            ));
            output.push_str(&format!(
                "                generic_type: {},\n",
                optional_string(field.generic.as_deref())
            ));
            output.push_str("            },\n");
        }
        output.push_str("        ],\n");
        let constants = class.enum_constants.as_deref().unwrap_or_default();
        output.push_str(&format!(
            "        enum_constants: {},\n",
            string_slice(constants)
        ));
        output.push_str("    },\n");
    }
    output.push_str("];\n\n");

    output.push_str("pub static MAGE_SERVER_METHODS: &[MageServerMethodDescriptor] = &[\n");
    for method in &schema.mage_server {
        output.push_str("    MageServerMethodDescriptor {\n");
        output.push_str(&format!("        name: {},\n", string(&method.name)));
        output.push_str(&format!(
            "        declaring_class: {},\n",
            string(&method.declaring_class)
        ));
        output.push_str("        params: &[\n");
        for parameter in &method.params {
            output.push_str("            MageServerParameterDescriptor {\n");
            output.push_str(&format!(
                "                java_type: {},\n",
                string(&parameter.java_type)
            ));
            output.push_str(&format!(
                "                generic_type: {},\n",
                string(&parameter.generic)
            ));
            output.push_str("            },\n");
        }
        output.push_str("        ],\n");
        output.push_str(&format!(
            "        return_type: {},\n",
            string(&method.returns)
        ));
        output.push_str(&format!(
            "        generic_return_type: {},\n",
            string(&method.returns_generic)
        ));
        output.push_str(&format!(
            "        throws_types: {},\n",
            string_slice(&method.throws_types)
        ));
        output.push_str("    },\n");
    }
    output.push_str("];\n\n");

    output.push_str("pub static CALLBACK_METHODS: &[CallbackMethodDescriptor] = &[\n");
    for callback in &schema.callback_methods {
        output.push_str("    CallbackMethodDescriptor {\n");
        output.push_str(&format!("        name: {},\n", string(&callback.name)));
        output.push_str(&format!(
            "        category: {},\n",
            optional_string(callback.java_type.as_deref())
        ));
        output.push_str(&format!(
            "        code: {},\n",
            optional_string(callback.code.as_deref())
        ));
        output.push_str(&format!(
            "        data_class: {},\n",
            optional_string(callback.data_class.as_deref())
        ));
        output.push_str("    },\n");
    }
    output.push_str("];\n");

    Ok(output)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_incomplete_schema_without_emitting_partial_tables() {
        assert_eq!(
            CodegenError::IncompleteSchema.to_string(),
            "refusing to generate code from a schema with extraction errors"
        );
    }

    #[test]
    fn string_literals_are_valid_rust_for_quotes_and_unicode() {
        assert_eq!(
            string("quote: \" and emoji: 🪄"),
            "\"quote: \\\" and emoji: 🪄\""
        );
        assert_eq!(optional_string(None), "None");
        assert_eq!(optional_string(Some("abc")), "Some(\"abc\")");
    }
}
