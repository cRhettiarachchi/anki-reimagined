// Copyright: Anki Software, LLC and contributors
// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

mod review;

use std::ffi::c_char;
use std::ffi::CStr;
use std::ffi::CString;
use std::panic::catch_unwind;
use std::panic::AssertUnwindSafe;
use std::path::PathBuf;

use anki::backend::Backend;
use anki::error::AnkiError;
use anki::error::SyncErrorKind;
use anki::prelude::I18n;
use anki::services::BackendCollectionService;
use anki::services::BackendSyncService;
use anki::services::CardRenderingService;
use anki::services::CardsService;
use anki::services::CollectionService;
use anki::services::DecksService;
use anki_proto::cards::SetManualStudyStatusRequest;
use anki_proto::collection::CreateBackupRequest;
use anki_proto::collection::OpenCollectionRequest;
use anki_proto::decks::DeckId;
use anki_proto::decks::DeckTreeNode;
use anki_proto::sync::FullUploadOrDownloadRequest;
use anki_proto::sync::SyncAuth;
use anki_proto::sync::SyncCollectionRequest;
use anki_proto::sync::SyncLoginRequest;
use anyhow::ensure;
use anyhow::Result;
use serde::Deserialize;
use serde_json::json;
use serde_json::Value;

#[derive(Deserialize)]
#[serde(tag = "command", rename_all = "snake_case")]
enum Request {
    Open {
        folder: String,
    },
    Close,
    Decks,
    Groups {
        deck: i64,
    },
    Card {
        id: i64,
    },
    Mark {
        deck: i64,
        id: i64,
        from: i32,
        to: i32,
    },
    Undo,
    MediaStatus,
    Compare {
        expected: String,
        typed: String,
        combining: bool,
        ignore_case: bool,
    },
    Login {
        username: String,
        password: String,
        endpoint: Option<String>,
    },
    Sync {
        auth: Credentials,
    },
    FullSync {
        auth: Credentials,
        upload: bool,
        backup_folder: String,
        media_usn: i32,
    },
}

#[derive(Deserialize)]
struct Credentials {
    key: String,
    endpoint: Option<String>,
}

impl From<Credentials> for SyncAuth {
    fn from(value: Credentials) -> Self {
        Self {
            hkey: value.key,
            endpoint: value.endpoint,
            io_timeout_secs: None,
        }
    }
}

fn deck_row(deck: DeckTreeNode) -> Value {
    json!({
        "id": deck.deck_id, "name": deck.name, "unmarked": deck.unmarked_count,
        "children": deck.children.into_iter().map(deck_row).collect::<Vec<_>>()
    })
}

fn execute(backend: &Backend, request: Request) -> Result<Value> {
    Ok(match request {
        Request::Open { folder } => {
            let root = PathBuf::from(folder);
            std::fs::create_dir_all(&root)?;
            backend.open_collection(OpenCollectionRequest {
                collection_path: root.join("collection.anki2").to_string_lossy().into_owned(),
                media_folder_path: root.join("collection.media").to_string_lossy().into_owned(),
                media_db_path: root
                    .join("collection.media.db2")
                    .to_string_lossy()
                    .into_owned(),
            })?;
            json!(true)
        }
        Request::Close => {
            backend.close_collection(Default::default())?;
            json!(true)
        }
        Request::Decks => {
            let tree = backend.with_col(DecksService::manual_study_deck_tree)?;
            json!(tree.children.into_iter().map(deck_row).collect::<Vec<_>>())
        }
        Request::Groups { deck } => {
            let cards = backend
                .with_col(|col| CardsService::get_manual_study_cards(col, DeckId { did: deck }))?;
            ensure!(!cards.deck_name.is_empty(), "This deck no longer exists.");
            json!({"name":cards.deck_name, "unmarked":cards.unmarked, "familiar":cards.familiar, "known":cards.known})
        }
        Request::Card { id } => backend.with_col(|col| review::card(col, id))?,
        Request::Compare {
            expected,
            typed,
            combining,
            ignore_case,
        } => {
            json!(
                backend
                    .with_col(|col| col.compare_answer(
                        anki_proto::card_rendering::CompareAnswerRequest {
                            expected,
                            provided: typed,
                            combining,
                            ignore_case
                        }
                    ))?
                    .val
            )
        }
        Request::MediaStatus => {
            let status = backend.media_sync_status()?;
            json!({"active":status.active, "progress":status.progress.map(|p| [p.checked, p.added, p.removed].join(" · "))})
        }
        Request::Mark { deck, id, from, to } => {
            let changed = backend.with_col(|col| {
                CardsService::set_manual_study_status(
                    col,
                    SetManualStudyStatusRequest {
                        card_id: id,
                        deck_id: deck,
                        expected: from,
                        status: to,
                    },
                )
            })?;
            json!(changed.count != 0)
        }
        Request::Undo => {
            let _ = backend.with_col(CollectionService::undo)?;
            json!(true)
        }
        Request::Login {
            username,
            password,
            endpoint,
        } => {
            let auth = backend.sync_login(SyncLoginRequest {
                username,
                password,
                endpoint,
            })?;
            json!(auth.hkey)
        }
        Request::Sync { auth } => {
            let response = backend.sync_collection(SyncCollectionRequest {
                auth: Some(auth.into()),
                sync_media: true,
            })?;
            json!({"required":response.required, "endpoint":response.new_endpoint, "message":response.server_message,"mediaUSN":response.server_media_usn})
        }
        Request::FullSync {
            auth,
            upload,
            backup_folder,
            media_usn,
        } => {
            if !upload {
                std::fs::create_dir_all(&backup_folder)?;
                let _ = backend.create_backup(CreateBackupRequest {
                    backup_folder,
                    force: true,
                    wait_for_completion: true,
                })?;
            }
            backend.full_upload_or_download(FullUploadOrDownloadRequest {
                auth: Some(auth.into()),
                upload,
                server_usn: Some(media_usn),
            })?;
            json!(true)
        }
    })
}

#[no_mangle]
pub extern "C" fn ar_create() -> *mut Backend {
    Box::into_raw(Box::new(Backend::new(I18n::new(&["en-US"]), false)))
}

/// # Safety
/// Pass a live handle and a NUL-terminated UTF-8 JSON request. Release the
/// returned string with ar_free_string. The Swift actor serializes all calls.
#[no_mangle]
pub unsafe extern "C" fn ar_call(handle: *const Backend, request: *const c_char) -> *mut c_char {
    let response = catch_unwind(AssertUnwindSafe(|| {
        let Some(backend) = handle.as_ref() else { return json!({"error":"Collection unavailable."}); };
        if request.is_null() { return json!({"error":"Missing request."}); }
        let result = serde_json::from_slice(CStr::from_ptr(request).to_bytes()).map_err(anyhow::Error::from)
            .and_then(|request| execute(backend, request));
        match result {
            Ok(value) => json!({"value":value}),
            Err(err) => {
                if let Some(cause) = err.downcast_ref::<AnkiError>() {
                    let expired = matches!(cause, AnkiError::SyncError { source } if source.kind == SyncErrorKind::AuthFailed);
                    let message = cause.message(&I18n::new(&["en-US"]));
                    json!({"error":message, "authentication":expired})
                } else {
                    json!({"error":err.to_string()})
                }
            }
        }
    })).unwrap_or_else(|_| json!({"error":"The collection operation failed."}));
    CString::new(response.to_string())
        .expect("JSON escapes NUL")
        .into_raw()
}

/// # Safety
/// Pass the pointer returned by ar_create exactly once, after all operations.
#[no_mangle]
pub unsafe extern "C" fn ar_destroy(handle: *mut Backend) {
    if !handle.is_null() {
        drop(Box::from_raw(handle));
    }
}

/// # Safety
/// Pass the pointer returned by ar_call exactly once.
#[no_mangle]
pub unsafe extern "C" fn ar_free_string(value: *mut c_char) {
    if !value.is_null() {
        drop(CString::from_raw(value));
    }
}
