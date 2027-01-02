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
                assert!(matches!(event.payload(), TypedCallbackPayload::GameMessage(_)));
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
                assert!(matches!(event.payload(), TypedCallbackPayload::GameMessage(_)));
            }
            "GAME_TARGET" => {
                assert_eq!(event.kind(), ClientEventKind::Prompt(PromptEventKind::Target));
                assert!(matches!(event.payload(), TypedCallbackPayload::GameMessage(_)));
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
                assert!(matches!(event.payload(), TypedCallbackPayload::GameMessage(_)));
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
