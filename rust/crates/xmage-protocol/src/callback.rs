//! The callback names and categories declared by
//! `mage.interfaces.callback.ClientCallbackMethod`.
//!
//! XMage currently declares 43 enum values. One value,
//! `GAME_REDRAW_GUI`, is a Swing-local event and is not sent by the server.
//! Keeping it in the catalog makes the enum complete without claiming that
//! every value is a server callback.

#[derive(Clone, Copy, Debug, Eq, Hash, PartialEq)]
pub enum CallbackCategory {
    Message,
    TableChange,
    Update,
    Dialog,
    ClientSideEvent,
}

#[derive(Clone, Copy, Debug, Eq, Hash, PartialEq)]
pub enum CallbackOrigin {
    Server,
    ClientLocal,
}

macro_rules! callback_catalog {
    ($(
        $variant:ident => $wire_name:literal, $category:ident, $origin:ident;
    )+) => {
        #[derive(Clone, Copy, Debug, Eq, Hash, PartialEq)]
        pub enum CallbackMethod {
            $($variant,)+
        }

        impl CallbackMethod {
            /// Every value in XMage's Java enum, in upstream declaration order.
            pub const ALL: &'static [Self] = &[
                $(Self::$variant,)+
            ];

            pub const fn wire_name(self) -> &'static str {
                match self {
                    $(Self::$variant => $wire_name,)+
                }
            }

            pub const fn category(self) -> CallbackCategory {
                match self {
                    $(Self::$variant => CallbackCategory::$category,)+
                }
            }

            pub const fn origin(self) -> CallbackOrigin {
                match self {
                    $(Self::$variant => CallbackOrigin::$origin,)+
                }
            }

            /// Parses the exact Java enum name. Unknown future names are not
            /// discarded by this API; callers keep the original string in the
            /// callback envelope and treat this result as an optional fast path.
            pub fn from_wire(value: &str) -> Option<Self> {
                match value {
                    $($wire_name => Some(Self::$variant),)+
                    _ => None,
                }
            }
        }
    };
}

callback_catalog! {
    ChatMessage          => "CHATMESSAGE",          Message,        Server;
    ShowUserMessage      => "SHOW_USERMESSAGE",     Message,        Server;
    ServerMessage        => "SERVER_MESSAGE",       Message,        Server;
    JoinedTable          => "JOINED_TABLE",         TableChange,    Server;
    StartTournament      => "START_TOURNAMENT",     TableChange,    Server;
    TournamentInit       => "TOURNAMENT_INIT",      TableChange,    Server;
    TournamentUpdate     => "TOURNAMENT_UPDATE",    Update,         Server;
    TournamentOver       => "TOURNAMENT_OVER",      TableChange,    Server;
    StartDraft           => "START_DRAFT",          TableChange,    Server;
    Sideboard            => "SIDEBOARD",            TableChange,    Server;
    Construct            => "CONSTRUCT",            TableChange,    Server;
    DraftOver            => "DRAFT_OVER",           TableChange,    Server;
    DraftInit            => "DRAFT_INIT",           TableChange,    Server;
    DraftPick            => "DRAFT_PICK",           TableChange,    Server;
    DraftUpdate          => "DRAFT_UPDATE",         Update,         Server;
    ShowTournament       => "SHOW_TOURNAMENT",      TableChange,    Server;
    WatchGame            => "WATCHGAME",            TableChange,    Server;
    ViewLimitedDeck      => "VIEW_LIMITED_DECK",    Message,        Server;
    ViewSideboard        => "VIEW_SIDEBOARD",       Message,        Server;
    UserRequestDialog    => "USER_REQUEST_DIALOG",  Dialog,         Server;
    GameRedrawGui        => "GAME_REDRAW_GUI",      ClientSideEvent, ClientLocal;
    StartGame            => "START_GAME",           TableChange,    Server;
    GameInit             => "GAME_INIT",            TableChange,    Server;
    GameUpdateAndInform  => "GAME_UPDATE_AND_INFORM", Update,       Server;
    GameInformPersonal   => "GAME_INFORM_PERSONAL", Message,        Server;
    GameError            => "GAME_ERROR",           Message,        Server;
    GameUpdate           => "GAME_UPDATE",          Update,         Server;
    GameTarget           => "GAME_TARGET",          Dialog,         Server;
    GameChooseAbility    => "GAME_CHOOSE_ABILITY",  Dialog,         Server;
    GameChoosePile       => "GAME_CHOOSE_PILE",     Dialog,         Server;
    GameChooseChoice     => "GAME_CHOOSE_CHOICE",   Dialog,         Server;
    GameAsk              => "GAME_ASK",             Dialog,         Server;
    GameSelect           => "GAME_SELECT",          Dialog,         Server;
    GamePlayMana         => "GAME_PLAY_MANA",       Dialog,         Server;
    GamePlayXmana        => "GAME_PLAY_XMANA",      Dialog,         Server;
    GameGetAmount        => "GAME_GET_AMOUNT",      Dialog,         Server;
    GameGetMultiAmount   => "GAME_GET_MULTI_AMOUNT", Dialog,        Server;
    GameOver             => "GAME_OVER",            TableChange,    Server;
    EndGameInfo          => "END_GAME_INFO",        TableChange,    Server;
    ReplayGame           => "REPLAY_GAME",          TableChange,    Server;
    ReplayInit           => "REPLAY_INIT",          TableChange,    Server;
    ReplayUpdate         => "REPLAY_UPDATE",        Update,         Server;
    ReplayDone           => "REPLAY_DONE",          TableChange,    Server;
}

pub const CALLBACK_METHOD_COUNT: usize = CallbackMethod::ALL.len();
pub const SERVER_CALLBACK_COUNT: usize = 42;

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashSet;

    #[test]
    fn catalog_contains_every_upstream_enum_value_once() {
        assert_eq!(CALLBACK_METHOD_COUNT, 43);

        let mut names = HashSet::new();
        for method in CallbackMethod::ALL {
            assert!(names.insert(method.wire_name()));
            assert_eq!(CallbackMethod::from_wire(method.wire_name()), Some(*method));
        }
    }

    #[test]
    fn only_the_swing_redraw_event_is_client_local() {
        let local: Vec<_> = CallbackMethod::ALL
            .iter()
            .copied()
            .filter(|method| method.origin() == CallbackOrigin::ClientLocal)
            .collect();

        assert_eq!(local, [CallbackMethod::GameRedrawGui]);
        assert_eq!(SERVER_CALLBACK_COUNT, 42);
    }

    #[test]
    fn categories_match_xmage_callback_groups() {
        assert_eq!(
            CallbackMethod::ChatMessage.category(),
            CallbackCategory::Message
        );
        assert_eq!(
            CallbackMethod::JoinedTable.category(),
            CallbackCategory::TableChange
        );
        assert_eq!(
            CallbackMethod::GameUpdate.category(),
            CallbackCategory::Update
        );
        assert_eq!(
            CallbackMethod::GameSelect.category(),
            CallbackCategory::Dialog
        );
        assert_eq!(
            CallbackMethod::GameRedrawGui.category(),
            CallbackCategory::ClientSideEvent
        );
    }

    #[test]
    fn unknown_future_callback_names_are_not_misclassified() {
        assert_eq!(CallbackMethod::from_wire("GAME_NEW_FEATURE"), None);
    }
}
