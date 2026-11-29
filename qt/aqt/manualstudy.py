# Copyright: Anki Software, LLC and contributors
# License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

from __future__ import annotations

import html
import json
from bisect import bisect_left, insort

from anki.cards import Card, CardId
from anki.cards_pb2 import ManualStudyCards
from anki.cards_pb2 import ManualStudyStatus as Status
from anki.collection import Collection, OpChanges, OpChangesWithCount
from anki.decks import DeckId
from anki.errors import NotFoundError
from anki.stdmodels import StockNotetypeKind, _get_stock_notetype
from aqt import AnkiQt
from aqt.browser.previewer import CardPreview
from aqt.errors import show_exception
from aqt.operations import CollectionOp, QueryOp
from aqt.qt import QTimer
from aqt.sound import av_player
from aqt.toolbar import BottomBar
from aqt.utils import shortcut, tooltip, tr


class ManualStudy(CardPreview):
    """Read cards in ID order, independent of the review queue."""

    def __init__(self, mw: AnkiQt, deck_id: DeckId) -> None:
        self.mw = mw
        self._web = mw.web
        self._deck_id = deck_id
        self._basic_css = _get_stock_notetype(mw.col, StockNotetypeKind.KIND_BASIC)[
            "css"
        ]
        self._view: Status.V | None = None
        self._groups: dict[Status.V, list[int]] = {
            Status.UNMARKED: [],
            Status.FAMILIAR: [],
            Status.KNOWN: [],
        }
        self._writing = False
        self._loading = False
        self._index = 0
        self._card: Card | None = None
        self._deck_name = ""
        self._generation = 0
        self._refresh_pending = False
        self._empty_page = False

    @property
    def _ids(self) -> list[int]:
        return self._groups[self._view] if self._view is not None else []

    def card(self) -> Card | None:
        return self._card

    def show(self) -> None:
        av_player.stop_and_clear_queue()
        self._view = None
        self._card = None
        self._empty_page = False
        self.mw.toolbar.set_study_header()
        self.mw.web.allow_drops = False
        self.mw.clearStateShortcuts()
        self.mw.setStateShortcuts([("Escape", self._back)])
        options = "".join(
            self.mw.button(
                command,
                f'<img src="/_anki/imgs/shiori-{icon}.svg" alt=""><strong>{html.escape(label)}</strong>'
                f'<span id="{command}-count"></span><img src="/_anki/imgs/shiori-chev.svg" alt="">',
                id=command,
                extra="disabled",
            )
            for command, icon, label in (
                ("view-deck", "unmarked", tr.qt_misc_unmarked()),
                ("view-familiar", "familiar", tr.qt_misc_familiar()),
                ("view-known", "known", tr.qt_misc_known()),
            )
        )
        self.mw.web.set_bridge_command(self._command, self)
        self.mw.web.stdHtml(
            f"""
<main class="shiori-page">
    <div class="eyebrow">{tr.actions_decks()} &nbsp;/&nbsp; {tr.qt_misc_study_groups()}</div>
    <h1 id="deck-name"></h1>{self.mw.button("back", "‹ &nbsp;" + tr.actions_decks(), id="back")}
    <div class="group-layout">
        <section class="group-panel"><h2 class="eyebrow">{tr.qt_misc_study_groups()}</h2>{options}</section>
        <aside class="scope-panel"><h2 class="eyebrow">{tr.qt_misc_deck_scope()}</h2>
            <h3 id="scope-name"></h3><p id="subdecks" hidden></p><hr>
            <p>{tr.qt_misc_card_order()}</p><strong>{tr.qt_misc_oldest_card_first()}</strong>
            {self.mw.button("options", tr.qt_misc_deck_actions())}</aside>
    </div>
</main>""",
            css=["css/shiori.css", "css/deckbrowser.css"],
            context=self,
        )
        BottomBar(self.mw, self.mw.bottomWeb).clear()
        self.mw.web.setFocus()
        self.refresh()

    def _card_body_classes(self, card: Card) -> str:
        classes = super()._card_body_classes(card)
        if card.note_type()["css"] == self._basic_css:
            classes += " shiori-paper"
        return classes

    def _show_study_screen(self) -> None:
        self._setup_web_view(extra_css=("css/shiori-card.css",))
        self.mw.clearStateShortcuts()
        self.mw.setStateShortcuts(
            [
                ("Left", lambda: self.move(-1)),
                ("Right", lambda: self.move(1)),
                ("Space", self.flip),
                ("E", self.edit),
                ("R", self.replay),
                ("F", lambda: self.mark(Status.FAMILIAR)),
                ("K", lambda: self.mark(Status.KNOWN)),
                ("U", lambda: self.mark(Status.UNMARKED)),
                ("Escape", self._back),
            ]
        )
        button = self.mw.button
        controls = f"""
<div class="manual-study">
    <div class="manual-nav" id="navigation">
        {button("previous", tr.qt_misc_previous_card(), "←", id="previous", extra="disabled")}
        {button("flip", tr.studying_show_answer(), "Space", id="flip", class_="primary", extra="disabled")}
        {button("next", tr.qt_misc_next_card(), "→", id="next", extra="disabled")}
    </div>
    <div class="manual-actions" id="card-actions">
        <span class="eyebrow">{tr.qt_misc_card_actions()}</span>
        {button("mark-familiar", tr.qt_misc_mark_familiar(), "F", id="mark-familiar", extra="disabled")}
        {button("mark-known", tr.qt_misc_mark_known(), "K", id="mark-known", extra="disabled")}
        {button("unmark", tr.qt_misc_unmark(), "U", id="unmark", extra="hidden")}
        {button("edit", tr.qt_misc_edit_note(), "E", id="edit", extra="disabled")}
    </div>
    <div class="manual-switch">
        {button("view-deck", tr.qt_misc_unmarked(), id="view-deck")}
        {button("view-familiar", tr.qt_misc_familiar(), id="view-familiar")}
        {button("view-known", tr.qt_misc_known(), id="view-known")}
    </div>
</div>"""
        BottomBar(self.mw, self.mw.bottomWeb).draw(controls, self, self._command)
        self.mw.web.setFocus()

    def op_executed(self, changes: OpChanges, handler: object | None = None) -> None:
        if handler is self:
            return
        if (
            changes.card
            or changes.note_text
            or changes.note
            or changes.deck
            or changes.notetype
        ):
            if not self._refresh_pending:
                # Legacy add-ons such as AnkiConnect call requireReset() just
                # before their write. Read after their event handler returns.
                self._refresh_pending = True
                QTimer.singleShot(0, self._refresh_after_operation)

    def _refresh_after_operation(self) -> None:
        self._refresh_pending = False
        if (
            self.mw.state == "manualStudy"
            and self.mw.manual_study is self
            and self.mw.col
        ):
            self.refresh()

    def refresh(self) -> None:
        self._generation += 1
        generation = self._generation

        self._loading = True

        choosing_group = self._view is None

        def get_data(col: Collection) -> tuple[ManualStudyCards, str]:
            cards = col._backend.get_manual_study_cards(self._deck_id)
            scope = ""
            if choosing_group and cards.deck_name:
                children = col.decks.children(self._deck_id)
                if len(children) > 3:
                    scope = col.tr.qt_misc_subdeck_count(count=len(children))
                elif children:
                    names = ", ".join(
                        name.removeprefix(cards.deck_name + "::")
                        for name, _ in children
                    )
                    scope = col.tr.qt_misc_includes_subdecks(name=names)
            return cards, scope

        def loaded(result: tuple[ManualStudyCards, str]) -> None:
            if not self._active() or self._generation != generation:
                return
            self._loading = False
            cards, scope = result
            if not cards.deck_name:
                self.mw.moveToState("deckBrowser")
                return
            self._deck_name = cards.deck_name
            self._groups = {
                Status.UNMARKED: list(cards.unmarked),
                Status.FAMILIAR: list(cards.familiar),
                Status.KNOWN: list(cards.known),
            }
            if self._view is None:
                self.mw.web.eval(f"""
document.getElementById("deck-name").textContent = {json.dumps(cards.deck_name)};
document.getElementById("scope-name").textContent = {json.dumps(cards.deck_name)};
document.getElementById("subdecks").textContent = {json.dumps(scope)};
document.getElementById("subdecks").hidden = {json.dumps(not scope)};
for (const [id, count] of Object.entries({{
    "view-deck": {len(cards.unmarked)},
    "view-familiar": {len(cards.familiar)},
    "view-known": {len(cards.known)},
}})) {{
    document.getElementById(id + "-count").textContent = count;
    document.getElementById(id).disabled = false;
}}
""")
            else:
                self._select_nearest(self._card.id if self._card else None)

        QueryOp(
            parent=self.mw,
            op=get_data,
            success=loaded,
        ).run_in_background()

    def _active(self) -> bool:
        return (
            self.mw.state == "manualStudy"
            and self.mw.manual_study is self
            and bool(self.mw.col)
        )

    def _select_nearest(self, anchor: CardId | None) -> None:
        ids = self._ids
        self._index = (
            min(bisect_left(ids, anchor), len(ids) - 1)
            if ids and anchor is not None
            else 0
        )
        self._load_current()

    def open_list(self, view: Status.V) -> None:
        if not self._loading and not self._writing and self._view != view:
            if self._view is None:
                self._show_study_screen()
            self._view = view
            self._index = 0
            self._load_current()

    def _back(self) -> None:
        if self._view is None:
            self.mw.moveToState("deckBrowser")
        elif not self._writing:
            self.show()

    def mark(self, target: Status.V) -> None:
        if (
            self._writing
            or not self._card
            or self._view is None
            or target == self._view
        ):
            return
        cid = self._card.id
        source = self._view
        self._writing = True
        self._update_controls()

        def moved(result: OpChangesWithCount) -> None:
            self._writing = False
            if not self._active():
                return
            if not result.count or self._loading:
                # A concurrent change can remove the card or invalidate a queued read.
                self.refresh()
                return
            src = self._groups[source]
            idx = bisect_left(src, cid)
            if idx == len(src) or src[idx] != cid:
                self.refresh()
                return
            src.pop(idx)
            insort(self._groups[target], cid)
            self._select_nearest(cid)
            tooltip(
                tr.qt_misc_undo_move_hint(shortcut=shortcut("Ctrl+Z")), parent=self.mw
            )

        def failed(exc: Exception) -> None:
            self._writing = False
            if self._active():
                self.refresh()
            show_exception(parent=self.mw, exception=exc)

        CollectionOp(
            parent=self.mw,
            op=lambda col: col._backend.set_manual_study_status(
                card_id=cid, deck_id=self._deck_id, expected=source, status=target
            ),
        ).success(moved).failure(failed).run_in_background(initiator=self)

    def _load_current(self) -> None:
        assert self._view is not None
        old = self._card
        if self._ids:
            if self._empty_page:
                self._setup_web_view(extra_css=("css/shiori-card.css",))
                self._empty_page = False
            try:
                self._card = self.mw.col.get_card(CardId(self._ids[self._index]))
            except NotFoundError:
                # A deletion can land after the ID query or between two key presses.
                self.refresh()
                return
            if not old or old.id != self._card.id:
                self._state = "question"
            # A note can be edited twice in the same second.
            self._last_state = None
            self._display_card()
        else:
            self._card = None
            self._state = "question"
            av_player.stop_and_clear_queue()
            if self._view == Status.FAMILIAR:
                message = tr.qt_misc_no_familiar_cards()
            elif self._view == Status.KNOWN:
                message = tr.qt_misc_no_known_cards()
            elif any(self._groups.values()):
                message = tr.qt_misc_all_cards_marked()
            else:
                message = tr.qt_misc_deck_is_empty()
            is_unmarked = self._view == Status.UNMARKED
            hint = (
                tr.qt_misc_revisit_marked()
                if is_unmarked and any(self._groups.values())
                else ""
            )
            add = (
                self.mw.button("add", tr.actions_add_note(), class_="primary", id="add")
                if is_unmarked
                else ""
            )
            self._empty_page = True
            self.mw.web.set_bridge_command(self._command, self)
            self.mw.web.stdHtml(
                f"""<main class="shiori-page empty-page"><section>
<div class="eyebrow">{self._group_names()[self._view]}</div>
<h2>{message}</h2><p>{hint}</p><div>{add} {self.mw.button("back", tr.qt_misc_study_groups())}</div>
</section></main>""",
                css=["css/shiori.css", "css/deckbrowser.css"],
                context=self,
            )
        self._update_controls()

    def _group_names(self) -> dict[Status.V, str]:
        return {
            Status.UNMARKED: tr.qt_misc_unmarked(),
            Status.FAMILIAR: tr.qt_misc_familiar(),
            Status.KNOWN: tr.qt_misc_known(),
        }

    def _update_controls(self) -> None:
        count = len(self._ids)
        position = (
            tr.qt_misc_manual_position(count=self._index + 1, total=count)
            if count
            else ""
        )
        flip = (
            tr.studying_show_answer()
            if self._state == "question"
            else tr.qt_misc_show_question()
        )
        names = self._group_names()
        view = self._view
        assert view is not None
        self.mw.toolbar.set_study_header(
            self._deck_name, names[view] if count else "", position
        )
        cid = str(self._card.id) if self._card else ""
        self.mw.bottomWeb.eval(f"""
(() => {{
    const el = id => document.getElementById(id);
    el("view-deck").hidden = {json.dumps(view == Status.UNMARKED)};
    el("view-deck").textContent = {json.dumps(f"{names[Status.UNMARKED]} ({len(self._groups[Status.UNMARKED])})")};
    el("view-familiar").hidden = {json.dumps(view == Status.FAMILIAR)};
    el("view-known").hidden = {json.dumps(view == Status.KNOWN)};
    el("view-familiar").textContent = {json.dumps(f"{names[Status.FAMILIAR]} ({len(self._groups[Status.FAMILIAR])})")};
    el("view-known").textContent = {json.dumps(f"{names[Status.KNOWN]} ({len(self._groups[Status.KNOWN])})")};
    el("flip").textContent = {json.dumps(flip)};
    el("previous").disabled = {json.dumps(self._index == 0)};
    el("next").disabled = {json.dumps(self._index + 1 >= count)};
    for (const id of ["previous", "flip", "next", "edit"]) el(id).hidden = {json.dumps(not count)};
    el("flip").disabled = el("edit").disabled = {json.dumps(not count)};
    el("mark-familiar").hidden = {json.dumps(not count or view == Status.FAMILIAR)};
    el("mark-known").hidden = {json.dumps(not count or view == Status.KNOWN)};
    el("unmark").hidden = {json.dumps(not count or view == Status.UNMARKED)};
    for (const id of ["mark-familiar", "mark-known", "unmark"]) {{
        el(id).disabled = {json.dumps(self._writing or not count)};
        el(id).onclick = () => pycmd(id + ":" + {json.dumps(cid)});
    }}
    el("navigation").hidden = el("card-actions").hidden = {json.dumps(not count)};
}})();
""")
        self.mw.bottomWeb.adjustHeightToFit()

    def move(self, offset: int) -> None:
        index = self._index + offset
        if not self._writing and 0 <= index < len(self._ids):
            self._index = index
            self._load_current()

    def flip(self) -> None:
        if self._card:
            self._state = "answer" if self._state == "question" else "question"
            self._load_current()

    def edit(self) -> None:
        if self._card:
            self.mw.onEditCurrent()

    def replay(self) -> None:
        if self._card:
            self._on_replay_audio()

    def _command(self, cmd: str) -> None:
        if self.mw.state != "manualStudy" or self.mw.manual_study is not self:
            return
        action, _, cid = cmd.partition(":")
        marks = {
            "mark-familiar": Status.FAMILIAR,
            "mark-known": Status.KNOWN,
            "unmark": Status.UNMARKED,
        }
        if action in marks:
            # A delayed click from the old footer must only refer to that card.
            if self._card and str(self._card.id) == cid:
                self.mark(marks[action])
        elif cmd == "view-deck":
            self.open_list(Status.UNMARKED)
        elif cmd == "view-familiar":
            self.open_list(Status.FAMILIAR)
        elif cmd == "view-known":
            self.open_list(Status.KNOWN)
        elif cmd == "back":
            self._back()
        elif cmd == "options" and self._view is None:
            self.mw.deckBrowser._showOptions(str(self._deck_id))
        elif cmd == "previous":
            self.move(-1)
        elif cmd == "next":
            self.move(1)
        elif cmd == "flip":
            self.flip()
        elif cmd == "edit":
            self.edit()
        elif cmd == "add":
            self.mw.onAddCard()
