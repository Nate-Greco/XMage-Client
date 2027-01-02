//! Validated, version-pinned metadata emitted by tools/schema-extract.
//!
//! Parsing this file does not replace the lossless Java object graph: unknown
//! runtime classes remain decodable even when absent from generated metadata.

use std::collections::{BTreeMap, BTreeSet};
use std::fmt;

use serde::{Deserialize, Serialize};

use crate::callback::CallbackMethod;

pub const EXPECTED_MAGE_VERSION: &str = "1.4.64-V1";
pub const EXPECTED_SCHEMA_VERSION: u32 = 1;

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WireSchema {
    pub schema_version: u32,
    pub generated_from: Vec<String>,
    pub mage_version: Option<String>,
    pub jdk_version: String,
    pub jar_sha256: BTreeMap<String, String>,
    pub class_count: usize,
    pub classes: Vec<JavaClassSchema>,
    pub mage_server: Vec<MageServerMethodSchema>,
    pub callback_methods: Vec<CallbackMethodSchema>,
    #[serde(default)]
    pub skipped: BTreeMap<String, String>,
    #[serde(default)]
    pub errors: BTreeMap<String, String>,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct JavaClassSchema {
    pub name: String,
    #[serde(rename = "suid")]
    pub serial_version_uid: i64,
    pub flags: u8,
    #[serde(rename = "super")]
    pub super_class: Option<String>,
    #[serde(rename = "genericSuper")]
    pub generic_super: Option<String>,
    #[serde(rename = "abstract")]
    pub is_abstract: bool,
    #[serde(rename = "enum")]
    pub is_enum: bool,
    pub externalizable: bool,
    pub array: bool,
    pub fields: Vec<JavaFieldSchema>,
    #[serde(rename = "enumConstants")]
    pub enum_constants: Option<Vec<String>>,
    #[serde(rename = "hasWriteObject")]
    pub has_write_object: bool,
    #[serde(rename = "hasReadObject")]
    pub has_read_object: bool,
    #[serde(rename = "hasWriteReplace")]
    pub has_write_replace: bool,
    #[serde(rename = "hasReadResolve")]
    pub has_read_resolve: bool,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct JavaFieldSchema {
    pub name: String,
    pub code: String,
    pub sig: Option<String>,
    pub generic: Option<String>,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MageServerMethodSchema {
    pub name: String,
    pub declaring_class: String,
    pub params: Vec<MageServerParameterSchema>,
    pub returns: String,
    pub returns_generic: String,
    #[serde(rename = "throws")]
    pub throws_types: Vec<String>,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct MageServerParameterSchema {
    #[serde(rename = "type")]
    pub java_type: String,
    pub generic: String,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct CallbackMethodSchema {
    pub name: String,
    #[serde(rename = "type")]
    pub java_type: Option<String>,
    pub code: Option<String>,
    #[serde(rename = "dataClass")]
    pub data_class: Option<String>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum SchemaError {
    Json(String),
    UnsupportedSchemaVersion(u32),
    WrongMageVersion {
        expected: &'static str,
        actual: Option<String>,
    },
    MissingSourceMetadata,
    MissingJarDigests,
    InvalidJarDigest {
        jar: String,
    },
    ClassCountMismatch {
        declared: usize,
        actual: usize,
    },
    DuplicateClass(String),
    InvalidFieldTypeCode {
        class: String,
        field: String,
        code: String,
    },
    CallbackCatalogMismatch {
        expected: Vec<String>,
        actual: Vec<String>,
    },
    DuplicateServerMethod(String),
}

impl fmt::Display for SchemaError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Json(message) => write!(formatter, "invalid XMage schema JSON: {message}"),
            Self::UnsupportedSchemaVersion(version) => {
                write!(formatter, "unsupported XMage schema version {version}")
            }
            Self::WrongMageVersion { expected, actual } => write!(
                formatter,
                "XMage schema version mismatch: expected {expected}, got {}",
                actual.as_deref().unwrap_or("<missing>")
            ),
            Self::MissingSourceMetadata => {
                formatter.write_str("XMage schema has no generator/JDK source metadata")
            }
            Self::MissingJarDigests => {
                formatter.write_str("XMage schema has no input JAR SHA-256 digests")
            }
            Self::InvalidJarDigest { jar } => {
                write!(
                    formatter,
                    "XMage schema has an invalid SHA-256 digest for {jar}"
                )
            }
            Self::ClassCountMismatch { declared, actual } => write!(
                formatter,
                "XMage schema declares {declared} classes but contains {actual}"
            ),
            Self::DuplicateClass(name) => {
                write!(formatter, "XMage schema repeats Java class {name}")
            }
            Self::InvalidFieldTypeCode { class, field, code } => write!(
                formatter,
                "XMage schema has invalid serialization type code {code:?} for {class}.{field}"
            ),
            Self::CallbackCatalogMismatch { expected, actual } => write!(
                formatter,
                "XMage callback enum does not match pinned catalog (expected {expected:?}, got {actual:?})"
            ),
            Self::DuplicateServerMethod(signature) => {
                write!(
                    formatter,
                    "XMage MageServer schema repeats method {signature}"
                )
            }
        }
    }
}

impl std::error::Error for SchemaError {}

impl WireSchema {
    pub fn parse(bytes: &[u8]) -> Result<Self, SchemaError> {
        let schema: Self =
            serde_json::from_slice(bytes).map_err(|error| SchemaError::Json(error.to_string()))?;
        schema.validate()?;
        Ok(schema)
    }

    pub fn validate(&self) -> Result<(), SchemaError> {
        if self.schema_version != EXPECTED_SCHEMA_VERSION {
            return Err(SchemaError::UnsupportedSchemaVersion(self.schema_version));
        }
        if self.mage_version.as_deref() != Some(EXPECTED_MAGE_VERSION) {
            return Err(SchemaError::WrongMageVersion {
                expected: EXPECTED_MAGE_VERSION,
                actual: self.mage_version.clone(),
            });
        }
        if self.generated_from.is_empty() || self.jdk_version.is_empty() {
            return Err(SchemaError::MissingSourceMetadata);
        }
        if self.jar_sha256.is_empty() {
            return Err(SchemaError::MissingJarDigests);
        }
        for (jar, digest) in &self.jar_sha256 {
            if digest.len() != 64 || !digest.bytes().all(|byte| byte.is_ascii_hexdigit()) {
                return Err(SchemaError::InvalidJarDigest { jar: jar.clone() });
            }
        }
        if self.class_count != self.classes.len() {
            return Err(SchemaError::ClassCountMismatch {
                declared: self.class_count,
                actual: self.classes.len(),
            });
        }

        let mut class_names = BTreeSet::new();
        for class in &self.classes {
            if !class_names.insert(class.name.as_str()) {
                return Err(SchemaError::DuplicateClass(class.name.clone()));
            }
            for field in &class.fields {
                if field.code.len() != 1
                    || !matches!(
                        field.code.as_bytes()[0],
                        b'B' | b'C' | b'D' | b'F' | b'I' | b'J' | b'S' | b'Z' | b'L' | b'['
                    )
                {
                    return Err(SchemaError::InvalidFieldTypeCode {
                        class: class.name.clone(),
                        field: field.name.clone(),
                        code: field.code.clone(),
                    });
                }
            }
        }

        let expected_callbacks: Vec<_> = CallbackMethod::ALL
            .iter()
            .map(|method| method.wire_name().to_owned())
            .collect();
        let actual_callbacks: Vec<_> = self
            .callback_methods
            .iter()
            .map(|method| method.name.clone())
            .collect();
        if actual_callbacks != expected_callbacks {
            return Err(SchemaError::CallbackCatalogMismatch {
                expected: expected_callbacks,
                actual: actual_callbacks,
            });
        }

        let mut method_signatures = BTreeSet::new();
        for method in &self.mage_server {
            let parameters = method
                .params
                .iter()
                .map(|parameter| parameter.java_type.as_str())
                .collect::<Vec<_>>()
                .join(",");
            let signature = format!("{}({parameters})", method.name);
            if !method_signatures.insert(signature.clone()) {
                return Err(SchemaError::DuplicateServerMethod(signature));
            }
        }
        Ok(())
    }

    pub fn is_complete(&self) -> bool {
        self.errors.is_empty()
    }

    pub fn class(&self, name: &str) -> Option<&JavaClassSchema> {
        self.classes.iter().find(|class| class.name == name)
    }

    pub fn callback(&self, name: &str) -> Option<&CallbackMethodSchema> {
        self.callback_methods
            .iter()
            .find(|method| method.name == name)
    }

    pub fn server_methods(&self, name: &str) -> impl Iterator<Item = &MageServerMethodSchema> {
        self.mage_server
            .iter()
            .filter(move |method| method.name == name)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn minimal_schema() -> WireSchema {
        WireSchema {
            schema_version: EXPECTED_SCHEMA_VERSION,
            generated_from: vec!["mage-common-1.4.64-V1.jar".into()],
            mage_version: Some(EXPECTED_MAGE_VERSION.into()),
            jdk_version: "21.0.13".into(),
            jar_sha256: BTreeMap::from([("mage-common-1.4.64-V1.jar".into(), "a".repeat(64))]),
            class_count: 1,
            classes: vec![JavaClassSchema {
                name: "mage.interfaces.callback.ClientCallback".into(),
                serial_version_uid: 1,
                flags: 2,
                super_class: None,
                generic_super: Some("java.lang.Object".into()),
                is_abstract: false,
                is_enum: false,
                externalizable: false,
                array: false,
                fields: vec![JavaFieldSchema {
                    name: "messageId".into(),
                    code: "I".into(),
                    sig: None,
                    generic: Some("int".into()),
                }],
                enum_constants: None,
                has_write_object: false,
                has_read_object: false,
                has_write_replace: false,
                has_read_resolve: false,
            }],
            mage_server: vec![MageServerMethodSchema {
                name: "connectUser".into(),
                declaring_class: "mage.interfaces.MageServer".into(),
                params: vec![
                    MageServerParameterSchema {
                        java_type: "java.lang.String".into(),
                        generic: "java.lang.String".into(),
                    },
                    MageServerParameterSchema {
                        java_type: "java.lang.String".into(),
                        generic: "java.lang.String".into(),
                    },
                ],
                returns: "boolean".into(),
                returns_generic: "boolean".into(),
                throws_types: vec![],
            }],
            callback_methods: CallbackMethod::ALL
                .iter()
                .map(|method| CallbackMethodSchema {
                    name: method.wire_name().into(),
                    java_type: None,
                    code: None,
                    data_class: None,
                })
                .collect(),
            skipped: BTreeMap::new(),
            errors: BTreeMap::new(),
        }
    }

    #[test]
    fn validates_a_release_pinned_schema_and_exposes_lookups() {
        let schema = minimal_schema();
        schema.validate().unwrap();

        assert!(schema.is_complete());
        assert_eq!(
            schema
                .class("mage.interfaces.callback.ClientCallback")
                .unwrap()
                .serial_version_uid,
            1
        );
        assert_eq!(schema.callback("GAME_SELECT").unwrap().name, "GAME_SELECT");
        assert_eq!(schema.server_methods("connectUser").count(), 1);
    }

    #[test]
    fn rejects_schema_generated_from_another_xmage_release() {
        let mut schema = minimal_schema();
        schema.mage_version = Some("1.4.63".into());
        assert!(matches!(
            schema.validate(),
            Err(SchemaError::WrongMageVersion { .. })
        ));
    }

    #[test]
    fn rejects_duplicate_class_descriptors() {
        let mut schema = minimal_schema();
        schema.classes.push(schema.classes[0].clone());
        schema.class_count = 2;
        assert!(matches!(
            schema.validate(),
            Err(SchemaError::DuplicateClass(_))
        ));
    }

    #[test]
    fn rejects_changed_callback_catalog() {
        let mut schema = minimal_schema();
        schema.callback_methods.pop();
        assert!(matches!(
            schema.validate(),
            Err(SchemaError::CallbackCatalogMismatch { .. })
        ));
    }

    #[test]
    fn rejects_invalid_serialization_field_codes() {
        let mut schema = minimal_schema();
        schema.classes[0].fields[0].code = "?".into();
        assert!(matches!(
            schema.validate(),
            Err(SchemaError::InvalidFieldTypeCode { .. })
        ));
    }

    #[test]
    fn preserves_extraction_errors_without_treating_them_as_validated_coverage() {
        let mut schema = minimal_schema();
        schema
            .errors
            .insert("mage.view.Optional".into(), "not found".into());
        schema.validate().unwrap();
        assert!(!schema.is_complete());
    }

    #[test]
    fn parses_the_extractor_json_field_names() {
        let schema = minimal_schema();
        let json = serde_json::to_vec(&schema).unwrap();
        let parsed = WireSchema::parse(&json).unwrap();
        assert_eq!(parsed, schema);
    }

    #[test]
    fn validates_the_checked_in_pinned_xmage_schema() {
        let schema = WireSchema::parse(include_bytes!(
            "../../../../schema/xmage-wire-1.4.64-V1.json"
        ))
        .expect("checked-in XMage wire schema should validate");

        assert_eq!(schema.mage_version.as_deref(), Some(EXPECTED_MAGE_VERSION));
        assert_eq!(schema.class_count, 161);
        assert_eq!(schema.mage_server.len(), 70);
        assert_eq!(schema.callback_methods.len(), 43);
        assert!(schema.is_complete());
    }

    #[test]
    fn checked_in_static_descriptors_match_the_pinned_xmage_release() {
        assert_eq!(crate::generated::XMAGE_VERSION, EXPECTED_MAGE_VERSION);
        assert_eq!(crate::generated::SCHEMA_VERSION, EXPECTED_SCHEMA_VERSION);
        assert_eq!(crate::generated::JAVA_CLASS_COUNT, 161);
        assert_eq!(crate::generated::MAGE_SERVER_METHOD_COUNT, 70);
        assert_eq!(
            crate::generated::CALLBACK_METHOD_COUNT,
            crate::CALLBACK_METHOD_COUNT
        );

        assert!(
            crate::generated::JAVA_CLASSES
                .iter()
                .any(|class| { class.name == "mage.interfaces.callback.ClientCallback" })
        );
        assert!(
            crate::generated::JAVA_CLASSES
                .iter()
                .any(|class| { class.name == "mage.view.GameView" })
        );
        assert!(
            crate::generated::MAGE_SERVER_METHODS
                .iter()
                .any(|method| { method.name == "connectUser" })
        );
    }

    #[test]
    fn every_static_descriptor_matches_the_pinned_json_schema() {
        let schema = WireSchema::parse(include_bytes!(
            "../../../../schema/xmage-wire-1.4.64-V1.json"
        ))
        .expect("checked-in XMage schema should validate");

        let classes = crate::generated::JAVA_CLASSES;
        assert_eq!(classes.len(), schema.classes.len());
        for (class, generated) in schema.classes.iter().zip(classes) {
            assert_eq!(generated.name, class.name);
            assert_eq!(generated.serial_version_uid, class.serial_version_uid);
            assert_eq!(generated.flags, class.flags);
            assert_eq!(generated.super_class, class.super_class.as_deref());
            assert_eq!(generated.generic_super, class.generic_super.as_deref());
            assert_eq!(generated.is_abstract, class.is_abstract);
            assert_eq!(generated.is_enum, class.is_enum);
            assert_eq!(generated.externalizable, class.externalizable);
            assert_eq!(generated.is_array, class.array);
            assert_eq!(generated.has_write_object, class.has_write_object);
            assert_eq!(generated.has_read_object, class.has_read_object);
            assert_eq!(generated.has_write_replace, class.has_write_replace);
            assert_eq!(generated.has_read_resolve, class.has_read_resolve);

            assert_eq!(generated.fields.len(), class.fields.len(), "{}", class.name);
            for (field, generated_field) in class.fields.iter().zip(generated.fields) {
                assert_eq!(generated_field.name, field.name, "{} field order", class.name);
                assert_eq!(
                    generated_field.type_code,
                    field.code.as_bytes()[0],
                    "{}.{} type",
                    class.name,
                    field.name
                );
                assert_eq!(generated_field.signature, field.sig.as_deref());
                assert_eq!(generated_field.generic_type, field.generic.as_deref());
            }

            assert_eq!(
                generated.enum_constants,
                class.enum_constants.as_deref().unwrap_or_default(),
                "{} enum constants",
                class.name
            );
        }

        let methods = crate::generated::MAGE_SERVER_METHODS;
        assert_eq!(methods.len(), schema.mage_server.len());
        for (method, generated) in schema.mage_server.iter().zip(methods) {
            assert_eq!(generated.name, method.name);
            assert_eq!(generated.declaring_class, method.declaring_class);
            assert_eq!(generated.return_type, method.returns);
            assert_eq!(generated.generic_return_type, method.returns_generic);
            assert_eq!(
                generated.throws_types,
                method.throws_types.iter().map(String::as_str).collect::<Vec<_>>()
            );
            assert_eq!(generated.params.len(), method.params.len(), "{} params", method.name);
            for (parameter, generated_parameter) in
                method.params.iter().zip(generated.params)
            {
                assert_eq!(generated_parameter.java_type, parameter.java_type);
                assert_eq!(generated_parameter.generic_type, parameter.generic);
            }
        }

        let callbacks = crate::generated::CALLBACK_METHODS;
        assert_eq!(callbacks.len(), schema.callback_methods.len());
        for (callback, generated) in schema.callback_methods.iter().zip(callbacks) {
            assert_eq!(generated.name, callback.name);
            assert_eq!(generated.category, callback.java_type.as_deref());
            assert_eq!(generated.code, callback.code.as_deref());
            assert_eq!(generated.data_class, callback.data_class.as_deref());
        }
    }

    #[test]
    fn validates_the_real_pinned_schema_when_ci_supplies_it() {
        let Ok(path) = std::env::var("XMAGE_SCHEMA_PATH") else {
            return;
        };

        let bytes = std::fs::read(&path).expect("read generated XMage schema");
        let schema = WireSchema::parse(&bytes).expect("validate generated XMage schema");
        assert!(schema.class_count > 0);
        assert!(!schema.mage_server.is_empty());
        assert!(
            schema.is_complete(),
            "schema extraction reported errors: {:?}",
            schema.errors
        );
    }
}
