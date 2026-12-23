from __future__ import annotations

import asyncio
import json
import threading
import time
import uuid
from collections import deque
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable

from .config import REPO_ROOT
from .learning_catalog import CatalogLesson


SPEAKER_PROMPT_PATH = REPO_ROOT / "Materials" / "Speaker_prompt.md"
SPEAKER_TARGET_REPLIES = 10
# Every Nth tutor question builds on the lesson's target form; the others vary within the situation.
SPEAKER_TARGET_FORM_EVERY = 3
SPEAKER_LEARNER_TURNS = frozenset(
    {"opening", "substantive", "correction_repeat", "help_or_clarification", "unclear"}
)
EXPECTED_DIALOGUE_LINE_COUNT = 20
MAX_DIALOGUE_LINE_CHARACTERS = 800
MAX_DIALOGUE_TOTAL_UTF8_BYTES = 12_000
MAX_GENERATED_LESSON_JSON_UTF8_BYTES = 64_000


class SpeakingContextError(ValueError):
    pass


def _required_lesson_text(payload: dict[str, Any], *path: str) -> str:
    current: Any = payload
    for key in path:
        if not isinstance(current, dict) or key not in current:
            raise SpeakingContextError(
                f"Speaking lesson context is missing {'.'.join(path)}."
            )
        current = current[key]
    if not isinstance(current, str) or not current.strip():
        raise SpeakingContextError(
            f"Speaking lesson context has invalid {'.'.join(path)}."
        )
    return current.strip()


def project_speaking_lesson_context(lesson: CatalogLesson) -> dict[str, Any]:
    payload = lesson.payload
    return {
        "id": lesson.lesson_id,
        "difficulty": _required_lesson_text(payload, "dialogue_task", "difficulty"),
        "communicative_goal": _required_lesson_text(
            payload, "lesson_intent", "communicative_function"
        ),
        "scenario": _required_lesson_text(payload, "dialogue_task", "scenario"),
        "grammar_focus": {
            "name": _required_lesson_text(
                payload, "grammar_target", "main_focus", "name"
            ),
            "description": _required_lesson_text(
                payload, "grammar_target", "main_focus", "description"
            ),
        },
        "rough_structure": {
            "opening": _required_lesson_text(payload, "dialogue_shape", "opening"),
            "middle": _required_lesson_text(payload, "dialogue_shape", "middle"),
            "ending": _required_lesson_text(payload, "dialogue_shape", "ending"),
        },
    }


def project_reference_dialogue(
    generated_lesson: dict[str, Any],
    *,
    expected_lesson_id: str,
) -> list[dict[str, str]]:
    try:
        encoded_size = len(json.dumps(generated_lesson, ensure_ascii=False).encode("utf-8"))
    except (TypeError, ValueError) as error:
        raise SpeakingContextError("Generated lesson must be valid JSON data.") from error
    if encoded_size > MAX_GENERATED_LESSON_JSON_UTF8_BYTES:
        raise SpeakingContextError("Generated lesson is too large.")

    lesson_id = generated_lesson.get("lesson_id")
    if lesson_id != expected_lesson_id:
        raise SpeakingContextError("Generated lesson ID does not match the requested lesson.")

    dialogue = generated_lesson.get("dialogue")
    if not isinstance(dialogue, list) or len(dialogue) != EXPECTED_DIALOGUE_LINE_COUNT:
        raise SpeakingContextError(
            f"Generated dialogue must contain exactly {EXPECTED_DIALOGUE_LINE_COUNT} lines."
        )

    projected: list[dict[str, str]] = []
    total_bytes = 0
    for index, line in enumerate(dialogue):
        if not isinstance(line, dict):
            raise SpeakingContextError(f"Generated dialogue line {index + 1} is invalid.")
        speaker = line.get("speaker")
        if speaker not in {"Anna", "Erik"}:
            raise SpeakingContextError(f"Generated dialogue line {index + 1} has an invalid speaker.")
        raw_text = line.get("text")
        if not isinstance(raw_text, str):
            raise SpeakingContextError(f"Generated dialogue line {index + 1} has invalid text.")
        text = raw_text.strip()
        if not text:
            raise SpeakingContextError(f"Generated dialogue line {index + 1} is empty.")
        if len(text) > MAX_DIALOGUE_LINE_CHARACTERS:
            raise SpeakingContextError(f"Generated dialogue line {index + 1} is too long.")
        if any(character in text for character in ("\x00", "\r", "\n")):
            raise SpeakingContextError(f"Generated dialogue line {index + 1} must be a single text line.")
        total_bytes += len(text.encode("utf-8"))
        if total_bytes > MAX_DIALOGUE_TOTAL_UTF8_BYTES:
            raise SpeakingContextError("Generated dialogue is too large.")
        projected.append({"speaker": str(speaker), "text": text})
    return projected


def build_speaker_instructions(
    lesson: CatalogLesson,
    generated_lesson: dict[str, Any],
    *,
    prompt_path: Path = SPEAKER_PROMPT_PATH,
) -> str:
    prompt = prompt_path.read_text(encoding="utf-8").strip()
    if not prompt:
        raise SpeakingContextError("Speaker prompt is empty.")
    lesson_context = project_speaking_lesson_context(lesson)
    dialogue = project_reference_dialogue(generated_lesson, expected_lesson_id=lesson.lesson_id)
    lesson_json = json.dumps(lesson_context, ensure_ascii=False, separators=(",", ":"))
    dialogue_json = json.dumps(dialogue, ensure_ascii=False, separators=(",", ":"))
    return (
        f"{prompt}\n\n"
        f"=== LESSON_CONTEXT ===\n{lesson_json}\n\n"
        f"=== REFERENCE_DIALOGUE ===\n{dialogue_json}"
    )


@dataclass
class TurnAudioBuffer:
    """In-memory PCM stream buffer for the latest committed tutor turn so a client that
    disconnects mid-stream can reconnect or replay without re-running STT/LLM/TTS."""

    turn_number: int
    client_turn_id: str | None
    transcript: str | None
    say: str
    practice_complete: bool
    sample_rate: int
    pcm_chunks: list[bytes] = field(default_factory=list)
    finished: bool = False
    error_detail: str | None = None
    condition: asyncio.Condition = field(default_factory=asyncio.Condition)
    drain_task: asyncio.Task[None] | None = None


@dataclass
class InFlightSpeakingTurn:
    """Tracks a claimed turn before first audio commits so a reconnecting client can wait on it."""

    client_turn_id: str | None
    is_opening: bool
    ready: asyncio.Event = field(default_factory=asyncio.Event)
    stream_buffer: TurnAudioBuffer | None = None
    error_status: int | None = None
    error_detail: str | None = None


@dataclass
class SpeakerConversation:
    """Server-owned turn state; the backend, not the model or client, decides when practice ends."""

    instructions: str
    transcription_context: str = ""
    planned: bool = False
    # Split mode: a checker and a conversationalist per reply (speaking_split.py); implies a stored plan.
    split: bool = False
    # Planned mode when the lesson had no stored plan yet: instructions are built when generation finishes.
    pending_plan: asyncio.Task[dict[str, Any]] | None = None
    messages: list[dict[str, str]] = field(default_factory=list)
    # Exact provider messages already sent (Claude path); replayed verbatim so the cached prefix and thinking blocks stay valid.
    provider_messages: list[dict[str, Any]] = field(default_factory=list)
    counted_replies: int = 0
    correction_pending: bool = False
    # Split mode: the sentence the learner was asked to repeat, and how often in a row they were asked.
    pending_sentence: str | None = None
    correction_requests: int = 0
    misheard_requests: int = 0
    completed: bool = False
    turn_in_progress: bool = False
    turn_number: int = 0
    in_flight_turn: InFlightSpeakingTurn | None = None
    latest_turn_stream: TurnAudioBuffer | None = None
    # Replier (speaking_replier.py): its system prompt and the conversation as numbered "Tutor:"/"Learner:"
    # lines, appended on every committed turn so a hint request only adds the closing ask.
    replier_instructions: str = ""
    replier_lines: list[str] = field(default_factory=list)
    # The suggestion for the current tutor line, keyed by line count, so tapping again does not call the model.
    replier_suggestion: tuple[int, str] | None = None
    replier_translation: tuple[int, asyncio.Task[str]] | None = None
    replier_in_progress: bool = False
    # English translation of the latest tutor line (speaking_translation.py), keyed by the number of
    # tutor lines so far; started as soon as the line exists, so it is usually done before it is asked for.
    tutor_translation: tuple[int, asyncio.Task[str]] | None = None

    @property
    def is_opening(self) -> bool:
        return not self.messages

    def _add_replier_line(self, speaker: str, text: str) -> None:
        self.replier_lines.append(f"{len(self.replier_lines) + 1}. {speaker}: {' '.join(text.split())}")

    def state(self) -> dict[str, Any]:
        if self.planned:
            return self.planned_state()
        return {
            "counted_replies": self.counted_replies,
            "closing_if_accepted": self.closing_if_accepted(),
            "target_form_turn": self.target_form_turn(),
        }

    def planned_state(self) -> dict[str, Any]:
        if self.is_opening:
            learner_reply: int | None = None
        else:
            # A correction repeat re-answers the reply already counted; any other reply is the next one.
            learner_reply = self.counted_replies if self.correction_pending else self.counted_replies + 1
        return {
            "learner_reply": learner_reply,
            "replies_left": SPEAKER_TARGET_REPLIES - (learner_reply or 0),
            "closing_if_accepted": self.closing_if_accepted(),
        }

    def closing_if_accepted(self) -> bool:
        if self.is_opening:
            return False
        if self.counted_replies >= SPEAKER_TARGET_REPLIES:
            return True
        return self.counted_replies == SPEAKER_TARGET_REPLIES - 1 and not self.correction_pending

    def target_form_turn(self) -> bool:
        if self.is_opening:
            return True
        # State is built before the model judges the latest reply: assume it counts unless it answers a correction.
        upcoming_reply = self.counted_replies + (0 if self.correction_pending else 1)
        return upcoming_reply % SPEAKER_TARGET_FORM_EVERY == 0

    def apply_turn(
        self,
        *,
        transcript: str | None,
        learner_turn: str,
        correcting: bool,
        say: str,
        provider_messages: list[dict[str, Any]] | None = None,
        requested_sentence: str | None = None,
        misheard: bool = False,
    ) -> None:
        closing_allowed = self.closing_if_accepted()
        if provider_messages:
            self.provider_messages.extend(provider_messages)
        if transcript is not None:
            self.messages.append({"role": "user", "content": transcript})
            self._add_replier_line("Learner", transcript)
        self.messages.append({"role": "assistant", "content": say})
        self._add_replier_line("Tutor", say)
        self.turn_number += 1
        if transcript is None:
            return
        if learner_turn == "substantive":
            self.counted_replies += 1
        # A clarification during a repeat still belongs to the already counted reply.
        self.correction_pending = correcting or (misheard and self.correction_pending)
        if correcting:
            self.correction_requests += 1
            self.pending_sentence = requested_sentence
        elif learner_turn in {"substantive", "correction_repeat"}:
            self.correction_requests = 0
            self.pending_sentence = None
            self.misheard_requests = 0
        if misheard:
            self.pending_sentence = None  # Do not bias the clarification toward a disputed phrase.
            self.misheard_requests += 1
        self.completed = (
            closing_allowed
            and not correcting
            and learner_turn in {"substantive", "correction_repeat"}
        )


@dataclass(frozen=True)
class SpeakingLease:
    user_id: int
    lesson_id: str
    session_id: str
    started_at_monotonic: float
    expires_at_monotonic: float


class SpeakingSessionLimitError(Exception):
    def __init__(self, message: str, *, status_code: int, retry_after_seconds: int) -> None:
        super().__init__(message)
        self.status_code = status_code
        self.retry_after_seconds = max(retry_after_seconds, 1)


class SpeakingTurnError(Exception):
    def __init__(self, message: str, *, status_code: int) -> None:
        super().__init__(message)
        self.status_code = status_code


class SpeakingSessionRegistry:
    """Process-local lease/rate guard holding each active Speaker conversation until it ends or expires."""

    def __init__(self, clock: Callable[[], float] = time.monotonic) -> None:
        self._clock = clock
        self._lock = threading.Lock()
        self._active: dict[int, SpeakingLease] = {}
        self._leases: dict[str, SpeakingLease] = {}
        self._conversations: dict[str, SpeakerConversation] = {}
        self._starts: dict[int, deque[float]] = {}

    def begin(
        self,
        user_id: int,
        *,
        lesson_id: str,
        instructions: str,
        transcription_context: str,
        timeout_seconds: int,
        planned: bool = False,
        split: bool = False,
        cooldown_seconds: int,
        window_seconds: int,
        max_starts_per_window: int,
        replace_active: bool = False,
    ) -> SpeakingLease:
        now = self._clock()
        with self._lock:
            self._expire_locked(now)
            active = self._active.get(user_id)
            if active is not None:
                if replace_active:
                    self._remove_locked(active)
                else:
                    raise SpeakingSessionLimitError(
                        "A Speaking practice is already active.",
                        status_code=409,
                        retry_after_seconds=int(active.expires_at_monotonic - now) + 1,
                    )

            starts = self._starts.setdefault(user_id, deque())
            cutoff = now - window_seconds
            while starts and starts[0] <= cutoff:
                starts.popleft()
            if starts and now - starts[-1] < cooldown_seconds:
                raise SpeakingSessionLimitError(
                    "Please wait briefly before starting another Speaking practice.",
                    status_code=429,
                    retry_after_seconds=int(cooldown_seconds - (now - starts[-1])) + 1,
                )
            if len(starts) >= max_starts_per_window:
                retry_after = int(starts[0] + window_seconds - now) + 1
                raise SpeakingSessionLimitError(
                    "Speaking practice start limit reached. Try again later.",
                    status_code=429,
                    retry_after_seconds=retry_after,
                )

            starts.append(now)
            lease = SpeakingLease(
                user_id=user_id,
                lesson_id=lesson_id,
                session_id=str(uuid.uuid4()),
                started_at_monotonic=now,
                expires_at_monotonic=now + timeout_seconds,
            )
            self._active[user_id] = lease
            self._leases[lease.session_id] = lease
            self._conversations[lease.session_id] = SpeakerConversation(
                instructions=instructions,
                transcription_context=transcription_context,
                planned=planned,
                split=split,
            )
            return lease

    def set_replier_instructions(self, session_id: str, instructions: str) -> None:
        with self._lock:
            conversation = self._conversations.get(session_id)
            if conversation is not None:
                conversation.replier_instructions = instructions

    def attach_pending_plan(self, session_id: str, plan: asyncio.Task[dict[str, Any]]) -> None:
        with self._lock:
            conversation = self._conversations.get(session_id)
            if conversation is not None:
                conversation.pending_plan = plan

    def claim_turn(self, user_id: int, lesson_id: str, session_id: str) -> SpeakerConversation:
        _, conversation, _, _ = self.claim_or_attach_turn(user_id, lesson_id, session_id)
        return conversation

    def claim_or_attach_turn(
        self,
        user_id: int,
        lesson_id: str,
        session_id: str,
        *,
        client_turn_id: str | None = None,
        is_opening_request: bool = False,
    ) -> tuple[str, SpeakerConversation, InFlightSpeakingTurn | None, TurnAudioBuffer | None]:
        """Claim a new turn, or reattach/replay when the client retries an in-flight or already committed turn."""
        with self._lock:
            self._expire_locked(self._clock())
            lease = self._leases.get(session_id)
            if lease is None or lease.user_id != user_id or lease.lesson_id != lesson_id:
                raise SpeakingTurnError("This Speaking practice has ended.", status_code=404)
            conversation = self._conversations[session_id]
            latest = conversation.latest_turn_stream
            if client_turn_id and latest is not None and latest.client_turn_id == client_turn_id:
                return ("replay", conversation, None, latest)
            if conversation.turn_in_progress:
                in_flight = conversation.in_flight_turn
                if in_flight is not None and (
                    (client_turn_id and in_flight.client_turn_id == client_turn_id)
                    or (is_opening_request and in_flight.is_opening)
                ):
                    return ("attach", conversation, in_flight, None)
                raise SpeakingTurnError("A Speaking turn is already in progress.", status_code=409)
            if conversation.completed:
                if is_opening_request and latest is not None and conversation.turn_number == 1:
                    return ("replay", conversation, None, latest)
                raise SpeakingTurnError("This Speaking practice is complete.", status_code=409)
            if is_opening_request and not conversation.is_opening and latest is not None and conversation.turn_number == 1:
                return ("replay", conversation, None, latest)
            in_flight = InFlightSpeakingTurn(
                client_turn_id=client_turn_id,
                is_opening=conversation.is_opening,
            )
            conversation.turn_in_progress = True
            conversation.in_flight_turn = in_flight
            return ("claimed", conversation, in_flight, None)

    def claim_reply_hint(self, user_id: int, lesson_id: str, session_id: str) -> SpeakerConversation:
        """The conversation for a Replier request: only on the learner's turn, one request at a time."""
        with self._lock:
            self._expire_locked(self._clock())
            lease = self._leases.get(session_id)
            if lease is None or lease.user_id != user_id or lease.lesson_id != lesson_id:
                raise SpeakingTurnError("This Speaking practice has ended.", status_code=404)
            conversation = self._conversations[session_id]
            if conversation.completed:
                raise SpeakingTurnError("This Speaking practice is complete.", status_code=409)
            if conversation.turn_in_progress or conversation.is_opening:
                raise SpeakingTurnError("Wait for the tutor to finish first.", status_code=409)
            if conversation.replier_in_progress:
                raise SpeakingTurnError("A reply suggestion is already on its way.", status_code=409)
            conversation.replier_in_progress = True
            return conversation

    def conversation(self, user_id: int, lesson_id: str, session_id: str) -> SpeakerConversation:
        """The live conversation, without claiming it (for read-only requests such as the translation)."""
        with self._lock:
            self._expire_locked(self._clock())
            lease = self._leases.get(session_id)
            if lease is None or lease.user_id != user_id or lease.lesson_id != lesson_id:
                raise SpeakingTurnError("This Speaking practice has ended.", status_code=404)
            return self._conversations[session_id]

    def snapshot(self, user_id: int, lesson_id: str, session_id: str) -> tuple[SpeakingLease, SpeakerConversation, int]:
        """Read-only snapshot of lease, conversation, and remaining TTL seconds."""
        now = self._clock()
        with self._lock:
            self._expire_locked(now)
            lease = self._leases.get(session_id)
            if lease is None or lease.user_id != user_id or lease.lesson_id != lesson_id:
                raise SpeakingTurnError("This Speaking practice has ended.", status_code=404)
            remaining = max(0, int(lease.expires_at_monotonic - now))
            return lease, self._conversations[session_id], remaining

    def latest_turn_state(
        self,
        user_id: int,
        lesson_id: str,
        session_id: str,
    ) -> tuple[InFlightSpeakingTurn | None, TurnAudioBuffer | None]:
        """Return any currently running turn or the latest committed turn buffer."""
        with self._lock:
            self._expire_locked(self._clock())
            lease = self._leases.get(session_id)
            if lease is None or lease.user_id != user_id or lease.lesson_id != lesson_id:
                raise SpeakingTurnError("This Speaking practice has ended.", status_code=404)
            conversation = self._conversations[session_id]
            in_flight = conversation.in_flight_turn if conversation.turn_in_progress else None
            return in_flight, conversation.latest_turn_stream

    def release_reply_hint(self, session_id: str) -> None:
        with self._lock:
            conversation = self._conversations.get(session_id)
            if conversation is not None:
                conversation.replier_in_progress = False

    def release_turn(self, session_id: str) -> None:
        with self._lock:
            conversation = self._conversations.get(session_id)
            if conversation is not None:
                conversation.turn_in_progress = False
                conversation.in_flight_turn = None

    def detach_active_on_completion(self, user_id: int, lesson_id: str, session_id: str) -> None:
        """Allow the learner to start a new session immediately while keeping the completed session
        readable for final audio playback and translation recovery until DELETE or lease expiry."""
        with self._lock:
            lease = self._leases.get(session_id)
            if lease is None or lease.user_id != user_id or lease.lesson_id != lesson_id:
                return
            active = self._active.get(user_id)
            if active is not None and active.session_id == session_id:
                self._active.pop(user_id, None)

    def get(self, user_id: int, lesson_id: str, session_id: str) -> SpeakingLease | None:
        with self._lock:
            self._expire_locked(self._clock())
            lease = self._leases.get(session_id)
            if lease is None or lease.user_id != user_id or lease.lesson_id != lesson_id:
                return None
            return lease

    def finish(self, user_id: int, lesson_id: str, session_id: str) -> SpeakingLease | None:
        with self._lock:
            lease = self._leases.get(session_id)
            if lease is None or lease.user_id != user_id or lease.lesson_id != lesson_id:
                return None
            self._remove_locked(lease)
            return lease

    def abort(self, user_id: int, lesson_id: str, session_id: str) -> SpeakingLease | None:
        """Release a failed start without charging it against start limits."""
        with self._lock:
            lease = self._leases.get(session_id)
            if lease is None or lease.user_id != user_id or lease.lesson_id != lesson_id:
                return None
            self._remove_locked(lease)
            starts = self._starts.get(user_id)
            if starts is not None:
                try:
                    starts.remove(lease.started_at_monotonic)
                except ValueError:
                    pass
                if not starts:
                    self._starts.pop(user_id, None)
            return lease

    def _expire_locked(self, now: float) -> None:
        for lease in [lease for lease in self._leases.values() if lease.expires_at_monotonic <= now]:
            self._remove_locked(lease)

    def _remove_locked(self, lease: SpeakingLease) -> None:
        self._leases.pop(lease.session_id, None)
        conversation = self._conversations.pop(lease.session_id, None)
        if conversation is not None:
            if conversation.tutor_translation is not None:
                conversation.tutor_translation[1].cancel()
            if conversation.replier_translation is not None:
                conversation.replier_translation[1].cancel()
            if (
                conversation.latest_turn_stream is not None
                and conversation.latest_turn_stream.drain_task is not None
                and not conversation.latest_turn_stream.drain_task.done()
            ):
                conversation.latest_turn_stream.drain_task.cancel()
        active = self._active.get(lease.user_id)
        if active is not None and active.session_id == lease.session_id:
            self._active.pop(lease.user_id, None)
