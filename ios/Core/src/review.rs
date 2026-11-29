// Copyright: Anki Software, LLC and contributors
// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

use anki::card_rendering::extract_av_tags;
use anki::cloze::extract_cloze_for_typing;
use anki::config::BoolKey;
use anki::error::OrInvalid;
use anki::error::Result;
use anki::latex::extract_latex;
use anki::prelude::Collection;
use anki::services::CardRenderingService;
use anki::services::CardsService;
use anki::template::RenderedNode;
use anki_proto::card_rendering::av_tag;
use anki_proto::cards::CardId;
use serde_json::json;
use serde_json::Value;

// Match desktop's two-pass rendering: FrontSide contains the question replay
// buttons, while only the answer's own clips belong to its autoplay queue.
fn join_nodes(nodes: Vec<RenderedNode>, front: &str) -> String {
    nodes
        .into_iter()
        .map(|node| match node {
            RenderedNode::Text { text } => text,
            RenderedNode::Replacement { field_name, .. } if field_name == "FrontSide" => {
                front.into()
            }
            RenderedNode::Replacement { current_text, .. } => current_text,
        })
        .collect()
}

fn side(col: &Collection, source: String, question: bool, svg: bool) -> (String, Vec<Value>) {
    let (text, tags) = extract_av_tags(source, question, col.tr());
    let (html, _) = extract_latex(&text, svg);
    let html = html.into_owned();
    let clips = tags
        .into_iter()
        .filter_map(|tag| tag.value)
        .map(|tag| match tag {
            av_tag::Value::SoundOrVideo(filename) => json!({"filename":filename}),
            av_tag::Value::Tts(tts) => {
                json!({"text":tts.field_text,"lang":tts.lang,"voices":tts.voices,"speed":tts.speed})
            }
        })
        .collect();
    (html, clips)
}

pub fn card(col: &mut Collection, id: i64) -> Result<Value> {
    let card = CardsService::get_card(col, CardId { cid: id })?;
    let rendered = col.render_existing_card(id.into(), false, true)?;
    let (front, question_clips) = side(
        col,
        join_nodes(rendered.qnodes, ""),
        true,
        rendered.latex_svg,
    );
    let (back, answer_clips) = side(
        col,
        join_nodes(rendered.anodes, &front),
        false,
        rendered.latex_svg,
    );
    let front = col.encode_iri_paths(front.into())?.val;
    let back = col.encode_iri_paths(back.into())?.val;
    let deck = if card.original_deck_id == 0 {
        card.deck_id
    } else {
        card.original_deck_id
    };
    let config = col.get_deck(deck.into())?.and_then(|d| d.config_id());
    let config = col
        .get_deck_config(config.unwrap_or(1.into()), true)?
        .unwrap_or_default()
        .inner;
    let note = col
        .storage
        .get_note(card.note_id.into())?
        .or_invalid("missing note")?;
    let marked = note
        .tags
        .iter()
        .any(|tag| tag.eq_ignore_ascii_case("marked"));
    let mut typing = Value::Null;
    if let Some((pattern, _)) = front
        .split_once("[[type:")
        .and_then(|(_, s)| s.split_once("]]"))
    {
        let nt = col
            .get_notetype(note.notetype_id)?
            .or_invalid("missing note type")?;
        let mut parts = pattern.rsplit(':');
        let name = parts.next().unwrap_or_default();
        if let Some(index) = nt.fields.iter().position(|f| f.name == name) {
            let modifiers: Vec<_> = parts.collect();
            let value = &note.fields()[index];
            let expected = if modifiers.contains(&"cloze") {
                extract_cloze_for_typing(value, card.template_idx as u16 + 1).into_owned()
            } else {
                value.clone()
            };
            typing = json!({"expected":expected, "combining":!modifiers.contains(&"nc"), "ignoreCase":modifiers.contains(&"ci"),
                "font":nt.fields[index].config.font_name,"size":nt.fields[index].config.font_size});
        }
    }
    Ok(
        json!({"id":id, "ordinal":card.template_idx+1, "flag":card.flags & 7,"marked":marked, "css":rendered.css,
        "front":{"html":front,"clips":question_clips}, "back":{"html":back,"clips":answer_clips},
        "typing":typing,"autoplay":!config.disable_autoplay, "replayQuestion":!config.skip_question_when_replaying_answer,
        "hidePlayButtons":col.get_config_bool(BoolKey::HideAudioPlayButtons)}),
    )
}

#[cfg(test)]
mod tests {
    use anki::collection::CollectionBuilder;
    use anki::notes::Note;
    use anki_proto::decks::DeckId;

    use super::*;

    #[test]
    fn frontside_replays_question_audio_without_autoplaying_it_again() -> Result<()> {
        let mut col = CollectionBuilder::default().build()?;
        let nt = col.get_notetype_by_name("Basic")?.unwrap();
        let mut note = Note::new(&nt);
        note.set_field(
            0,
            "<ruby>猫<rt>ねこ</rt></ruby><img src=\"cat #1.gif\">[sound:cat.mp3]",
        )?;
        note.set_field(1, "[sound:answer.mp3]")?;
        col.add_note(&mut note, 1.into())?;
        let cards = CardsService::get_manual_study_cards(&mut col, DeckId { did: 1 })?;
        let result = card(&mut col, cards.unmarked[0])?;
        let question = result["front"]["html"].as_str().unwrap();
        let answer = result["back"]["html"].as_str().unwrap();
        assert!(question.contains("<rt>ねこ</rt>"));
        assert!(question.contains("cat%20%231.gif"));
        assert!(answer.contains(question));
        assert!(answer.contains("[anki:play:a:0]"));
        assert_eq!(result["front"]["clips"], json!([{"filename":"cat.mp3"}]));
        assert_eq!(result["back"]["clips"], json!([{"filename":"answer.mp3"}]));
        Ok(())
    }
}
