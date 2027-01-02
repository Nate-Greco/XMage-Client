use std::io::{Cursor, Read};

use bytes::Bytes;
use xmage_java_ser::DecodeLimits;
use xmage_jboss_remoting::{CallbackRecord, decode_next_callback_record};
use xmage_client_core::{
    ClientEvent, ClientEventKind, MessageEventKind, PromptEventKind, TableChangeEventKind,
    TypedCallbackPayload, UpdateEventKind, decode_callback_invocation,
};

const CAPTURED_CALLBACKS: &[u8] =
    include_bytes!("../fixtures/live-callbacks.bin.gz");

#[test]
fn sanitized_live_server_callbacks_decode_and_project_into_swift_ready_events() {
    let mut decoder = flate2::read::GzDecoder::new(CAPTURED_CALLBACKS);
    let mut bundle = Vec::new();
    decoder.read_to_end(&mut bundle).expect("fixture bundle gzip");

    assert_eq!(&bundle[..5], b"XMCB\x01");
    let mut input = Cursor::new(&bundle[5..]);
    let mut count = [0_u8; 1];
    input.read_exact(&mut count).unwrap();
    assert_eq!(count[0], 9, "the checked-in fixture corpus should stay deliberate");

    let mut seen = Vec::with_capacity(usize::from(count[0]));
    for _ in 0..count[0] {
        let mut name_length = [0_u8; 1];
        input.read_exact(&mut name_length).unwrap();
        let mut name = vec![0; usize::from(name_length[0])];
        input.read_exact(&mut name).unwrap();
        let method = String::from_utf8(name).expect("ASCII callback method");

        let mut record_length = [0_u8; 4];
        input.read_exact(&mut record_length).unwrap();
        let mut record = vec![0; u32::from_be_bytes(record_length) as usize];
        input.read_exact(&mut record).unwrap();

        let limits = DecodeLimits::default();
        let CallbackRecord::Message {
            version,
            payload,
            decoded,
        } = decode_next_callback_record(&record, limits)
            .unwrap_or_else(|error| panic!("{method}: JBoss callback decode: {error:?}"))
        else {
            panic!("{method}: expected callback message");
        };
        assert_eq!(version, 22, "{method}: Remoting version");
        assert_eq!(decoded.bytes_consumed, record.len(), "{method}: complete record");

        let callback = decode_callback_invocation(
            decoded.graph,
            payload,
            Bytes::from(record),
            limits,
        )
        .unwrap_or_else(|error| panic!("{method}: callback decode: {error:?}"));
        assert_eq!(callback.envelope.method_name(), method);
        assert!(callback.payload_was_compressed, "{method}: expected compressed XMage payload");
        assert!(callback.payload_node.is_some(), "{method}: missing application payload");

        let event = ClientEvent::from_callback(callback);
        match method.as_str() {
            "CHATMESSAGE" => {
                assert_eq!(event.kind(), ClientEventKind::Message(MessageEventKind::Chat));
                assert!(matches!(event.payload(), TypedCallbackPayload::ChatMessage(_)));
            }
            "GAME_ASK" => {
                assert_eq!(event.kind(), ClientEventKind::Prompt(PromptEventKind::Ask));
                let TypedCallbackPayload::GameMessage(message) = event.payload() else {
                    panic!("GAME_ASK should expose a typed game message");
                };
                assert!(message.game_view_typed.is_some(), "ask prompt should preserve its game snapshot");
                assert!(
                    message.options_entries.as_ref().is_some_and(|entries| !entries.is_empty()),
                    "ask prompt should preserve its option map"
                );
            }
            "GAME_INIT" => {
                assert_eq!(
                    event.kind(),
                    ClientEventKind::TableChange(TableChangeEventKind::GameInit)
                );
                assert!(matches!(event.payload(), TypedCallbackPayload::GameSnapshot(_)));
            }
            "GAME_SELECT" => {
                assert_eq!(event.kind(), ClientEventKind::Prompt(PromptEventKind::Select));
                let TypedCallbackPayload::GameMessage(message) = event.payload() else {
                    panic!("GAME_SELECT should expose a typed game message");
                };
                assert!(message.game_view_typed.is_some(), "select prompt should preserve its game snapshot");
                assert!(
                    message.options_entries.as_ref().is_some_and(|entries| !entries.is_empty()),
                    "select prompt should preserve its option map"
                );
            }
            "GAME_TARGET" => {
                assert_eq!(event.kind(), ClientEventKind::Prompt(PromptEventKind::Target));
                let TypedCallbackPayload::GameMessage(message) = event.payload() else {
                    panic!("GAME_TARGET should expose a typed game message");
                };
                assert_eq!(
                    message.target_value_class_names.as_ref().map(Vec::len),
                    Some(2),
                    "target payload should retain both Java value classes"
                );
                assert_eq!(
                    message.target_ids.as_ref().map(Vec::len),
                    Some(2),
                    "target payload should retain its UUID set"
                );
                assert!(message.game_view_typed.is_some(), "target prompt should preserve its game snapshot");
            }
            "GAME_UPDATE" => {
                assert_eq!(event.kind(), ClientEventKind::Update(UpdateEventKind::GameSnapshot));
                assert!(matches!(event.payload(), TypedCallbackPayload::GameSnapshot(_)));
            }
            "GAME_UPDATE_AND_INFORM" => {
                assert_eq!(
                    event.kind(),
                    ClientEventKind::Update(UpdateEventKind::GameSnapshotWithInform)
                );
                let TypedCallbackPayload::GameMessage(message) = event.payload() else {
                    panic!("GAME_UPDATE_AND_INFORM should expose a typed game message");
                };
                let players = message
                    .game_view_typed
                    .as_ref()
                    .and_then(|view| view.player_views.as_ref());
                assert!(
                    players.is_some_and(|players| players.len() >= 2),
                    "inform update should retain both player views"
                );
                assert!(message.message.is_some(), "inform update should retain its message");
            }
            "JOINED_TABLE" => {
                assert_eq!(
                    event.kind(),
                    ClientEventKind::TableChange(TableChangeEventKind::JoinedTable)
                );
                assert!(matches!(event.payload(), TypedCallbackPayload::TableMessage(_)));
            }
            "START_GAME" => {
                assert_eq!(
                    event.kind(),
                    ClientEventKind::TableChange(TableChangeEventKind::StartGame)
                );
                assert!(matches!(event.payload(), TypedCallbackPayload::TableMessage(_)));
            }
            other => panic!("unexpected captured callback method: {other}"),
        }
        seen.push(method);
    }

    assert_eq!(input.position() as usize, input.get_ref().len(), "no trailing bytes");
    seen.sort();
    assert_eq!(
        seen,
        [
            "CHATMESSAGE",
            "GAME_ASK",
            "GAME_INIT",
            "GAME_SELECT",
            "GAME_TARGET",
            "GAME_UPDATE",
            "GAME_UPDATE_AND_INFORM",
            "JOINED_TABLE",
            "START_GAME",
        ]
    );
}
