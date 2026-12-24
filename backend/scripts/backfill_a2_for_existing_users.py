#!/usr/bin/env python3
"""Backfill A2 lessons as completed for existing users who already have B1/B2 completions.

Dry-run by default; pass `--apply` to update the database.
Idempotent: skips users who already have any completed A2 lesson.
"""

from __future__ import annotations

import argparse
from pathlib import Path

from app.config import REPO_ROOT
from app.db import Database
from app.learning_catalog import LearningCatalog


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apply", action="store_true", help="Write changes to the SQLite database.")
    parser.add_argument(
        "--db-path",
        type=Path,
        default=REPO_ROOT / "backend" / "data" / "svenska.db",
        help="Path to svenska.db (defaults to backend/data/svenska.db).",
    )
    args = parser.parse_args()

    db_path = args.db_path
    database = Database(db_path)
    catalog = LearningCatalog.load()
    a2_lesson_ids = [lesson.lesson_id for lesson in catalog.lessons if lesson.course_level == "A2"]

    with database._connect() as connection:
        user_rows = connection.execute("SELECT id, email, apple_sub FROM users ORDER BY id").fetchall()

    candidates: list[tuple[int, str]] = []
    for row in user_rows:
        user_id = int(row["id"])
        completed = database.completed_lesson_ids(user_id=user_id)
        has_b1_or_b2 = any(lid.startswith(("b1_", "b2_")) for lid in completed)
        has_a2 = any(lid.startswith("a2_") for lid in completed)
        if has_b1_or_b2 and not has_a2:
            label = row["email"] or str(row["apple_sub"])[:24]
            candidates.append((user_id, label))

    mode = "APPLY" if args.apply else "DRY-RUN"
    print(f"[{mode}] Database: {db_path}")
    print(f"[{mode}] Found {len(candidates)} existing B1/B2 user(s) without A2 completions (A2 count={len(a2_lesson_ids)}).")

    total_marked = 0
    for user_id, label in candidates:
        if args.apply:
            marked = database.mark_lessons_completed_by_placement(user_id=user_id, lesson_ids=a2_lesson_ids)
            total_marked += marked
            print(f"  user_id={user_id} ({label}): marked {marked} A2 lessons completed")
        else:
            print(f"  user_id={user_id} ({label}): would mark {len(a2_lesson_ids)} A2 lessons completed")

    if args.apply:
        print(f"[APPLY] Done. Total lesson rows marked completed: {total_marked}")
    else:
        print("[DRY-RUN] No changes written. Pass --apply to execute.")


if __name__ == "__main__":
    main()
