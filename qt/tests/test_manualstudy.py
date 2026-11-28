# Copyright: Anki Software, LLC and contributors
# License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

from pathlib import Path
from unittest.mock import MagicMock

import pytest

from anki.collection import Collection, OpChanges
from aqt.manualstudy import ManualStudy
from aqt.operations import QueryOp


def test_manual_study_revisits_edited_future_cards_without_grading(
    qapp, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    col = Collection(str(tmp_path / "collection.anki2"))
    try:
        parent = col.decks.id("Words")
        child = col.decks.id("Words::Places")

        def add(front, deck):
            note = col.new_note(col.models.current())
            note.fields[0] = front
            col.add_note(note, deck)
            return note.card_ids()[0]

        first = add("Island", child)
        second = add("Coast", parent)
        col.sched.set_due_date([first, second], "12!")
        col.sched.suspend_cards([second])

        def scheduling():
            return (
                col.db.all("select * from cards order by id"),
                col.db.all("select * from revlog order by id"),
            )

        before = scheduling()
        assert before[1]
        mw = MagicMock()
        mw.col = col
        mw.state = "manualStudy"
        study = mw.manual_study = ManualStudy(mw, parent)
        # Exercise the collection reads synchronously, leaving the Qt operation
        # notification on the real event loop.
        monkeypatch.setattr(
            QueryOp, "run_in_background", lambda op: op._success(op._op(col))
        )
        monkeypatch.setattr(study, "_display_card", lambda: None)
        monkeypatch.setattr(study, "_update_controls", lambda: None)
        monkeypatch.setattr(study, "_show_study_screen", lambda: None)
        study.refresh()
        study._command("view-deck")
        study.move(-1)
        assert study.card().id == first
        study.flip()
        assert study.state() == "answer"
        study.move(1)
        study.move(1)
        assert study.card().id == second
        assert study.state() == "question"

        note = study.card().note()
        note.fields[1] = "Shoreline"
        study.op_executed(col.update_note(note))
        qapp.processEvents()
        study.move(-1)
        study.move(1)
        study.flip()
        assert study.card().id == second
        assert "Shoreline" in study.card().answer()
        assert scheduling() == before

        # AnkiConnect announces changes before writing in the same Qt event.
        study.op_executed(OpChanges(note=True))
        third = add("Hill", child)
        qapp.processEvents()
        assert study.card().id == second
        study.move(1)
        assert study.card().id == third

        col.remove_notes([study.card().nid])
        study.refresh()
        assert study.card().id == second
    finally:
        col.close()


def test_classifying_one_sibling_advances_and_empty_lists_stay_accessible(
    qapp, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    from anki.cards_pb2 import ManualStudyStatus as Status
    from aqt.operations import CollectionOp

    col = Collection(str(tmp_path / "collection.anki2"))
    try:
        parent = col.decks.id("Words")
        child = col.decks.id("Words::Reverse")
        model = next(
            m for m in col.models.all() if len(m["tmpls"]) == len(m["flds"]) == 2
        )
        note = col.new_note(model)
        note.fields = ["Island", "Shima"]
        col.add_note(note, parent)
        first, second = sorted(note.card_ids())
        col.set_deck([second], child)
        mw = MagicMock()
        mw.col = col
        mw.state = "manualStudy"
        study = mw.manual_study = ManualStudy(mw, parent)
        monkeypatch.setattr(
            QueryOp, "run_in_background", lambda op: op._success(op._op(col))
        )
        monkeypatch.setattr(
            CollectionOp,
            "run_in_background",
            lambda op, **kwargs: op._success(op._op(col)),
        )
        monkeypatch.setattr(study, "_display_card", lambda: None)
        monkeypatch.setattr("aqt.manualstudy.tr", col.tr)
        monkeypatch.setattr("aqt.manualstudy.tooltip", lambda *args, **kwargs: None)
        mw.button.side_effect = lambda command, label, **kwargs: label
        monkeypatch.setattr(study, "_show_study_screen", lambda: None)
        study.show()
        assert study.card() is None
        study._command("view-known")
        assert study.card() is None
        study._command("back")
        study._command("view-deck")
        assert study.card().id == first

        study.mark(Status.FAMILIAR)
        assert study.card().id == second
        # A double-click delivered after advancing cannot classify its sibling.
        study._command(f"mark-known:{first}")
        assert study.card().id == second
        study.mark(Status.KNOWN)
        assert study.card() is None
        study._command("back")
        assert study.card() is None
        study._command("view-known")
        assert study.card().id == second
        study.flip()
        assert study.state() == "answer"
        study.mark(Status.FAMILIAR)
        assert study.card() is None
        study.open_list(Status.FAMILIAR)
        assert study.card().id == first
        assert study.state() == "question"
        study.mark(Status.UNMARKED)
        assert study.card().id == second
        study.open_list(Status.UNMARKED)
        assert study.card().id == first

        col.undo()
        study.refresh()
        assert study.card() is None
        study.open_list(Status.FAMILIAR)
        assert study.card().id == first
        study.move(1)
        assert study.card().id == second
        assert list(col._backend.get_manual_study_cards(child).familiar) == [second]
    finally:
        col.close()
