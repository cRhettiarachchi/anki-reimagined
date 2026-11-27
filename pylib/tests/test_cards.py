# Copyright: Anki Software, LLC and contributors
# License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

# coding: utf-8

from tests.shared import getEmptyCol


def test_delete():
    col = getEmptyCol()
    note = col.newNote()
    note["Front"] = "1"
    note["Back"] = "2"
    col.addNote(note)
    cid = note.cards()[0].id
    col.sched.answerCard(col.sched.getCard(), 2)
    col.remove_cards_and_orphaned_notes([cid])
    assert col.card_count() == 0
    assert col.note_count() == 0
    assert col.db.scalar("select count() from notes") == 0
    assert col.db.scalar("select count() from cards") == 0
    assert col.db.scalar("select count() from graves") == 2


def test_misc():
    col = getEmptyCol()
    note = col.newNote()
    note["Front"] = "1"
    note["Back"] = "2"
    col.addNote(note)
    c = note.cards()[0]
    id = col.models.current()["id"]
    assert c.template()["ord"] == 0


def test_genrem():
    col = getEmptyCol()
    note = col.newNote()
    note["Front"] = "1"
    note["Back"] = ""
    col.addNote(note)
    assert len(note.cards()) == 1
    m = col.models.current()
    mm = col.models
    # adding a new template should automatically create cards
    t = mm.new_template("rev")
    t["qfmt"] = "{{Front}}2"
    t["afmt"] = ""
    mm.add_template(m, t)
    mm.save(m, templates=True)
    assert len(note.cards()) == 2
    # if the template is changed to remove cards, they'll be removed
    t = m["tmpls"][1]
    t["qfmt"] = "{{Back}}"
    mm.save(m, templates=True)
    rep = col._backend.get_empty_cards()
    rep = col._backend.get_empty_cards()
    for n in rep.notes:
        col.remove_cards_and_orphaned_notes(n.card_ids)
    assert len(note.cards()) == 1
    # if we add to the note, a card should be automatically generated
    note.load()
    note["Back"] = "1"
    note.flush()
    assert len(note.cards()) == 2


def test_empty_cards_special_fields():
    col = getEmptyCol()
    note = col.newNote()
    note["Front"] = "1"
    note["Back"] = "1"
    col.addNote(note)
    assert len(note.cards()) == 1
    m = col.models.current()
    mm = col.models
    t = m["tmpls"][0]
    t["qfmt"] = "{{^Deck}}{{Back}}{{/Deck}}"
    mm.save(m, templates=True)
    rep = col._backend.get_empty_cards()
    assert len(rep.notes) == 1


def test_gendeck():
    col = getEmptyCol()
    cloze = col.models.by_name("Cloze")
    note = col.new_note(cloze)
    note["Text"] = "{{c1::one}}"
    col.addNote(note)
    assert col.card_count() == 1
    assert note.cards()[0].did == 1
    # set the model to a new default col
    newId = col.decks.id("new")
    col.set_aux_notetype_config(cloze["id"], "lastDeck", newId)
    col.models.save(cloze, updateReqs=False)
    # a newly generated card should share the first card's col
    note["Text"] += "{{c2::two}}"
    note.flush()
    assert note.cards()[1].did == 1
    # and same with multiple cards
    note["Text"] += "{{c3::three}}"
    note.flush()
    assert note.cards()[2].did == 1
    # if one of the cards is in a different col, it should revert to the
    # model default
    c = note.cards()[1]
    c.did = newId
    c.flush()
    note["Text"] += "{{c4::four}}"
    note.flush()
    assert note.cards()[3].did == newId


def test_manual_mark_preserves_other_card_data_through_undo_and_reopen(tmp_path):
    import json

    from anki.cards_pb2 import ManualStudyStatus as Status
    from anki.collection import Collection

    path = str(tmp_path / "collection.anki2")
    col = Collection(path)
    try:
        deck = col.decks.id("Japanese")
        note = col.new_note(col.models.current())
        note.fields[0] = "海"
        col.add_note(note, deck)
        (cid,) = note.card_ids()
        col.sched.set_due_date([cid], "15!")
        col.set_user_flag_for_cards(5, [cid])
        card = col.get_card(cid)
        # Use the entire add-on data allowance, including a same-named key.
        card.custom_data = '{"arMark":"' + "x" * 87 + '"}'
        assert len(card.custom_data) == 100
        col.update_card(card)
        col.db.execute(
            """update cards set data = json_set(data, '$.foreign', json('[1,2]'),
               '$.s', 123.4567890123) where id = ?""",
            cid,
        )

        def snapshot():
            rows = col.db.all(
                """select id,nid,did,ord,type,queue,due,ivl,factor,reps,lapses,
                   left,odue,odid,flags,data from cards order by id"""
            )
            *columns, data = rows[0]
            data = json.loads(data)
            data.pop("arMark", None)
            return columns, data, col.db.all("select * from revlog order by id")

        before = snapshot()
        assert before[2]
        col._backend.set_manual_study_status(
            card_id=cid, deck_id=deck, expected=Status.UNMARKED, status=Status.KNOWN
        )
        assert snapshot() == before
        col.undo()
        assert list(col._backend.get_manual_study_cards(deck).unmarked) == [cid]
        assert snapshot() == before
        col.redo()
        assert snapshot() == before
    finally:
        col.close()

    col = Collection(path)
    try:
        assert list(col._backend.get_manual_study_cards(deck).known) == [cid]
        assert snapshot() == before
    finally:
        col.close()
