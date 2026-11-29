// Copyright: Anki Software, LLC and contributors
// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

use std::collections::HashMap;
use std::path::Path;

use anki_io::copy_file;
use anki_io::new_tempfile_in_parent_of;
use anki_io::read_file;
use anki_proto::cards::ManualStudyStatus;
use rusqlite::Connection;

use crate::prelude::*;
use crate::storage::card::data::CardData;

// Stock Anki rebuilds cards.data from known fields during incremental sync, but
// preserves the flags byte and only uses its low three bits for flag colors.
// These three patterns exist only on the wire. Other flag patterns pass
// through.
const MASK: u8 = 0xf8;
const UNMARKED: u8 = 0xe0;
const FAMILIAR: u8 = 0xe8;
const KNOWN: u8 = 0xf0;

pub(super) fn pack(flags: u8, mark: ManualStudyStatus) -> u8 {
    if flags & MASK != 0 {
        return flags;
    }
    flags
        | match mark {
            ManualStudyStatus::Unmarked => UNMARKED,
            ManualStudyStatus::Familiar => FAMILIAR,
            ManualStudyStatus::Known => KNOWN,
        }
}

pub(super) fn unpack(flags: u8) -> Option<ManualStudyStatus> {
    match flags & MASK {
        UNMARKED => Some(ManualStudyStatus::Unmarked),
        FAMILIAR => Some(ManualStudyStatus::Familiar),
        KNOWN => Some(ManualStudyStatus::Known),
        _ => None,
    }
}

// Full sync sends an SQLite file instead of card entries. Transform a copy so
// the live collection continues to expose the original flags and add-on data.
pub(super) fn file_for_upload(path: &Path) -> Result<Vec<u8>> {
    let temp = new_tempfile_in_parent_of(path)?;
    copy_file(path, temp.path())?;
    {
        let db = Connection::open(temp.path())?;
        db.execute(
            "update cards set flags = flags | case json_extract(iif(json_valid(data),data,'{}'),'$.arMark')
             when 1 then ?1 when 2 then ?2 else ?3 end where (flags & ?4) = 0",
            (FAMILIAR, KNOWN, UNMARKED, MASK),
        )?;
    }
    Ok(read_file(temp.path())?)
}

pub(super) fn unpack_download(db: &Connection) -> Result<()> {
    let decoded = db.execute(
        "update cards set data = case (flags & ?1)
           when ?2 then json_set(iif(json_valid(data),data,'{}'),'$.arMark',1)
           when ?3 then json_set(iif(json_valid(data),data,'{}'),'$.arMark',2)
           else case when json_valid(data) then json_remove(data,'$.arMark') else data end end,
         flags = flags & 7 where (flags & ?1) in (?2,?3,?4)",
        (MASK, FAMILIAR, KNOWN, UNMARKED),
    )?;
    // A whole collection published in the new format is already authoritative.
    if decoded > 0
        && decoded == db.query_row("select count(*) from cards", [], |r| r.get::<_, usize>(0))?
    {
        record_repair(db)?;
    }
    Ok(())
}

fn record_repair(db: &Connection) -> Result<()> {
    db.execute(
        "create table if not exists ar_group_sync_v1 (id integer primary key)",
        [],
    )?;
    Ok(())
}

pub(super) type LegacyGroups = HashMap<CardId, ManualStudyStatus>;

impl Collection {
    // Desktop is the source for the initial repair. A phone with an old,
    // already-acknowledged snapshot must not publish that snapshot back.
    pub(super) fn legacy_desktop_groups(&self) -> Result<Option<LegacyGroups>> {
        if cfg!(target_os = "ios")
            || self.server
            || self.storage.db.query_row(
                "select exists(select 1 from sqlite_master where name='ar_group_sync_v1')",
                [],
                |r| r.get::<_, bool>(0),
            )?
        {
            return Ok(None);
        }
        let mut stmt = self.storage.db.prepare("select id, data from cards")?;
        let groups = stmt
            .query_map([], |r| {
                Ok((r.get(0)?, r.get::<_, CardData>(1)?.manual_study_status()))
            })?
            .collect::<std::result::Result<LegacyGroups, _>>()?;
        Ok((!groups.is_empty()).then_some(groups))
    }

    pub(super) fn publish_legacy_groups(&self, groups: LegacyGroups, last_sync: Usn) -> Result<()> {
        // The remote cards have already been merged. Patch only their group on
        // the current row, keeping remote reviews and ignoring deleted cards.
        for (id, status) in groups {
            if let Some(card) = self.storage.get_card(id)? {
                let mtime = if card.usn.is_pending_sync(last_sync) {
                    TimestampSecs(card.mtime.0.saturating_add(1))
                } else {
                    card.mtime
                };
                if card.manual_study_status == status {
                    self.storage
                        .db
                        .prepare_cached("update cards set usn=-1, mod=? where id=?")?
                        .execute((mtime, id))?;
                } else {
                    self.storage
                        .set_manual_study_status(id, status, mtime, Usn(-1))?;
                }
            }
        }
        // Committed in the same transaction as the successful normal sync.
        record_repair(&self.storage.db)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sync::collection::chunks::CardEntry;
    use crate::tests::NoteAdder;

    #[test]
    fn groups_survive_a_stock_relay_with_their_flag_colors_and_custom_data() {
        for status in [
            ManualStudyStatus::Unmarked,
            ManualStudyStatus::Familiar,
            ManualStudyStatus::Known,
        ] {
            for flag in 0..=7 {
                let card = Card {
                    manual_study_status: status,
                    flags: flag,
                    custom_data: r#"{"arMark":5}"#.into(),
                    ..Default::default()
                };
                let mut entry = CardEntry::from(card);
                // Stock sync reconstructs the data from its known fields.
                entry.data = r#"{"cd":"{\"arMark\":5}"}"#.into();
                let card = Card::from(entry);
                assert_eq!(card.manual_study_status, status);
                assert_eq!(card.flags, flag);
                assert_eq!(card.custom_data, r#"{"arMark":5}"#);
            }
        }
    }

    #[test]
    fn legacy_repair_keeps_incoming_reviews_and_skips_deleted_cards() -> Result<()> {
        let mut col = Collection::new();
        let note = NoteAdder::basic(&mut col).add(&mut col);
        let id = col.storage.card_ids_of_notes(&[note.id])?[0];
        let mut card = col.storage.get_card(id)?.unwrap();
        card.manual_study_status = ManualStudyStatus::Known;
        col.storage.update_card(&card)?;
        let mut snapshot = col.legacy_desktop_groups()?.unwrap();
        snapshot.insert(CardId(123), ManualStudyStatus::Familiar);
        card.manual_study_status = ManualStudyStatus::Unmarked;
        card.interval = 17;
        card.usn = Usn(4);
        col.storage.update_card(&card)?;
        col.publish_legacy_groups(snapshot, Usn(4))?;
        let repaired = col.storage.get_card(id)?.unwrap();
        assert_eq!(repaired.manual_study_status, ManualStudyStatus::Known);
        assert_eq!(repaired.interval, 17);
        assert!(repaired.mtime > card.mtime);
        assert_eq!(repaired.usn, Usn(-1));
        assert!(col.storage.get_card(CardId(123))?.is_none());
        assert!(col.legacy_desktop_groups()?.is_none());
        Ok(())
    }
}
