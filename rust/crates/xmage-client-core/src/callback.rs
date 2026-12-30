//! Immutable callback boundary values.
//!
//! The raw Java-serialized callback is retained alongside the optional JSON
//! projection. `Bytes` makes cloning this envelope cheap: the byte storage is
//! reference-counted and is not copied for every downstream subscriber.

use bytes::Bytes;
use uuid::Uuid;
use xmage_protocol::{CallbackCategory, CallbackMethod, CallbackOrigin};

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct CallbackEnvelope {
    method_name: Box<str>,
    known_method: Option<CallbackMethod>,
    message_id: i32,
    object_id: Option<Uuid>,
    raw_serialized_callback: Bytes,
    projected_payload_json: Option<Bytes>,
}

impl CallbackEnvelope {
    pub fn new(
        method_name: impl Into<Box<str>>,
        message_id: i32,
        object_id: Option<Uuid>,
        raw_serialized_callback: Bytes,
        projected_payload_json: Option<Bytes>,
    ) -> Self {
        let method_name = method_name.into();
        let known_method = CallbackMethod::from_wire(&method_name);

        Self {
            method_name,
            known_method,
            message_id,
            object_id,
            raw_serialized_callback,
            projected_payload_json,
        }
    }

    /// Original enum name exactly as received. Kept even when the method is new
    /// to this client version.
    pub fn method_name(&self) -> &str {
        &self.method_name
    }

    /// Known method fast path. Unknown future values remain available through
    /// [Self::method_name] and the original serialized callback.
    pub fn known_method(&self) -> Option<CallbackMethod> {
        self.known_method
    }

    pub fn category(&self) -> Option<CallbackCategory> {
        self.known_method.map(CallbackMethod::category)
    }

    pub fn origin(&self) -> Option<CallbackOrigin> {
        self.known_method.map(CallbackMethod::origin)
    }

    pub fn is_server_callback(&self) -> bool {
        self.origin() == Some(CallbackOrigin::Server)
    }

    pub fn message_id(&self) -> i32 {
        self.message_id
    }

    pub fn object_id(&self) -> Option<Uuid> {
        self.object_id
    }

    /// Full original Java-serialized callback, before decompression or mapping.
    pub fn raw_serialized_callback(&self) -> &Bytes {
        &self.raw_serialized_callback
    }

    /// UTF-8 JSON bytes projected from the callback payload. It is deliberately
    /// kept opaque here; consumers can decode it only when they need JSON.
    pub fn projected_payload_json(&self) -> Option<&Bytes> {
        self.projected_payload_json.as_ref()
    }

    /// Bytes retained by this envelope, for callback queue backpressure.
    pub fn retained_bytes(&self) -> usize {
        self.raw_serialized_callback
            .len()
            .saturating_add(self.projected_payload_json.as_ref().map_or(0, Bytes::len))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn envelope_retains_unknown_method_and_raw_bytes() {
        let raw = Bytes::from_static(b"java-stream");
        let projection = Bytes::from_static(br#"{"newField":true}"#);
        let envelope = CallbackEnvelope::new(
            "GAME_NEW_FEATURE",
            17,
            None,
            raw.clone(),
            Some(projection.clone()),
        );

        assert_eq!(envelope.method_name(), "GAME_NEW_FEATURE");
        assert_eq!(envelope.known_method(), None);
        assert_eq!(envelope.raw_serialized_callback(), &raw);
        assert_eq!(envelope.projected_payload_json(), Some(&projection));
        assert!(!envelope.is_server_callback());
    }

    #[test]
    fn envelope_classifies_known_server_and_local_events() {
        let server = CallbackEnvelope::new("GAME_SELECT", 4, None, Bytes::new(), None);
        let local = CallbackEnvelope::new("GAME_REDRAW_GUI", 5, None, Bytes::new(), None);

        assert!(server.is_server_callback());
        assert!(!local.is_server_callback());
        assert_eq!(server.category(), Some(CallbackCategory::Dialog));
    }

    #[test]
    fn cloning_envelope_shares_immutable_bytes() {
        let bytes = Bytes::from_static(b"large-callback");
        let envelope = CallbackEnvelope::new("GAME_UPDATE", 8, None, bytes.clone(), None);
        let cloned = envelope.clone();

        assert_eq!(cloned.raw_serialized_callback(), &bytes);
        assert_eq!(cloned, envelope);
    }
}
