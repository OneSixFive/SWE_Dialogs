# Step 6: Mer

Part of the [Android migration roadmap](./ROADMAP.md). Goal: the Mer tab matches iOS `MoreView` in `SWE_Dialogs/SWE_Dialogs/ContentView.swift`, minus the legacy parts dima chose to skip (custom TTS "Berätta egen dialog" and "Mina dialoger" history, 2026-12-09).

No backend calls beyond sign-out, and nothing paid.

## UI (`ui/more/MoreScreen.kt`)

- Wordmark (40 sp).
- **Brass account plate**:
  - A brass vertical gradient (brass lightened 15 % down to brassDark), corner radius 8, a brass screw in each corner, and a drop shadow.
  - Rows show a label on the left (label font 10, walnutDeep 75 %) and a value on the right (digits font 13, walnutDeep, one line with a middle ellipsis):
    - `ANVÄNDARE`: the email, or "Apple-ID" when there is none
    - `MODELL`: 1983
    - `TILLVERKAD`: i Sverige
- **Guarded sign-out switch** (a recessed panel):
  - Left: a rust switch under a hinged ochre→ink guard. Tapping it lifts the guard (a 0.2 s flip about its top edge) or lowers it again.
  - Middle: `LOGGA UT`, with "Lyft skyddet först" or "Tryck igen för att logga ut" underneath.
  - Right: a rust power key (58×52), enabled only while the guard is up. It opens a confirmation dialog "Logga ut?" with Logga ut / Avbryt. Avbryt also lowers the guard.
- Footer: `Svenska · Version <versionName> (<versionCode>)` in label font 10, soft.
- The content scrolls, so small screens work.

## Verification (emulator, test account; free)

1. The plate shows the test account's email, Modell 1983 and Tillverkad i Sverige.
2. The power key is disabled until the guard is lifted. Lifting the guard changes the hint, and tapping the guard again lowers it.
3. Power opens the dialog. Avbryt closes it and lowers the guard. Logga ut returns to sign-in, and the test sign-in works again afterwards.
4. The version line matches the build.
