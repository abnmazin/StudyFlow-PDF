# LaTeX Writing Mode — Audit & Update Brief

Date: 2026-12-13 · Branch: `V9` · Purpose: hand-off document for Claude to
review and fully update the LaTeX feature. Everything below was confirmed by
reading the files named; line numbers are from this branch as of the date
above. No code was changed for this report.

---

## 1. Executive summary

"LaTeX mode" is **not a separate editor**. It is a boolean (`isLatex`) carried by
a text annotation (`PdfComment`) and by the current text tool. When true:

- the note is rendered with `Math.tex(...)` from `flutter_math_fork` instead of
  a plain `Text`;
- editing shows a floating **math toolbar overlay** (live preview + symbol
  buttons) instead of / above the normal text field;
- the `isLatex` flag is persisted through JSON, Isar, and Firestore sync.

There are **two independent LaTeX surfaces** in the app:

1. **Annotation LaTeX mode** (the "write in LaTeX mode" the user means): a text
   note on the PDF page whose content is LaTeX and is rendered as math.
2. **AI chat LaTeX rendering**: the AI is prompted to emit `$...$` / `$$...$$`,
   and the chat bubble parses those into `Math.tex` via custom markdown
   builders. This is read-only math from the model, not user-authored LaTeX.

A third related surface is the **mini calculator / power calculator**, which use
`Math.tex` only to display results; they are listed for completeness, not part of
the annotation feature.

---

## 2. User flow — annotation LaTeX mode

1. User selects the **Text tool** (`ToolType.text`) in the viewer.
2. Taps the page → `_addTextAt` creates an empty `PdfComment` carrying the
   current tool state, including `isLatex` (`pdf_viewer_widget_gestures.dart:233`).
3. The note enters edit mode; `DraggableTextWidget` builds an inline `TextField`.
4. If `isLatex` is on, the widget inserts a global `OverlayEntry`
   (`_MathOverlayWidget`) pinned to the bottom of the screen
   (`draggable_text_widget.dart:467`, widget at `:1022`).
   - Live preview (top of overlay) renders the text field with `Math.tex`
     inside a `FittedBox`, capped at `maxHeight: 80` and the panel at 220
     (`:1131`–`:1189`, caps at `:1142` and `:1107`).
   - Symbol buttons insert LaTeX snippets at the cursor: `∞ ( ) ∑ ∫ _ ^ √ x/y`
     (`:1284`–`:1346`).
5. The `isLatex` flag can be toggled **live**, from three places (see §6).
6. On save (`endEditing`), `isLatex` from the temp style map is written into the
   persisted `PdfComment`.

When not editing, a `isLatex` comment renders via `Math.tex` with forced LTR
(`draggable_text_widget.dart:893`–`:901`). Non-LaTeX notes render as plain
`Text` with RTL/LTR detection and Unicode bidi isolation
(`:902`–`:921`).

---

## 3. Data model & persistence

| Layer | Field / key | File:line |
|---|---|---|
| Domain model `PdfComment` | `final bool isLatex` | `lib/models/annotations.dart:129`, ctor `:149` |
| Domain JSON | `'isLatex': isLatex` | `annotations.dart:174` |
| Domain from JSON | `isLatex: json['isLatex'] ?? false` | `annotations.dart:194` |
| Domain `copyWith` | `bool? isLatex` / `?? this.isLatex` | `annotations.dart:218`, `:238` |
| Local DB `IsarComment` | `bool isLatex = false` | `lib/models/isar_models.dart:309` |
| Generated Isar schema | property + serializers | `lib/models/isar_models.g.dart:11011`, `:11138`, `:11172` |
| Domain → Isar | `..isLatex = c.isLatex` | `lib/services/file_manager_service.dart:1406` |
| JSON → Isar | `..isLatex = json['isLatex'] ?? false` | `file_manager_service.dart:1475` |
| Isar → domain (load) | `isLatex: ic.isLatex` | `lib/providers/app_state.dart:2138` |
| Trash snapshot type | `itemType = comment.isLatex ? 'math' : 'comment'` | `app_state.dart:3503` |
| Firestore upload | `{"...": "...", 'kind': 'comment'}` from `c.toJson()` | `lib/services/sync_service.dart:1081`–`:1083` (also `:891`–`:896`) |
| Editing temp styles | `'isLatex': comment.isLatex` | `app_state.dart:4218` |
| Style update in temp map | `if (isLatex != null) styles['isLatex'] = isLatex` | `app_state.dart:4247` |
| Apply style to persisted comment | `isLatex: isLatex ?? old.isLatex` | `app_state.dart:4297` |
| Commit on edit end | `isLatex: styles['isLatex']` | `app_state.dart:4339` |

Notes:
- `isLatex` round-trips through **JSON → Isar → Firestore** because sync uploads
  `PdfComment.toJson()`, which includes the flag.
- `DeletedAnnotation.itemType` distinguishes `'math'` from `'comment'`, so the
  trash UI can treat them differently (`isar_models.dart:346`, `app_state.dart:3503`).
- `isar_models.g.dart` is generated. Any Isar field change requires:
  `dart run build_runner build --delete-conflicting-outputs` (never `npx`).

---

## 4. File inventory

### Core widget (rendering + editing + overlay)
- `lib/widgets/draggable_text_widget.dart` — the whole annotation renderer.
  - `isLatex` input `:26`, `onToggleLatex` `:46`.
  - Overlay lifecycle: `_showOverlay`/`_removeOverlay` `:467`–`:494`; triggered on
    edit `:220`, `:560`, and on live toggle `:586`–`:601`.
  - Direction: LaTeX forced LTR, plain text auto RTL/LTR `:625`–`:630`.
  - Editing `TextField` `:769`–`:843`; `onChanged` calls the auto-solver `:830`.
  - **Auto-solve** `_tryAutoSolveLatex` `:352`–`:439` (see defect D4).
  - Display `Math.tex` `:893`–`:901`; plain `Text` `:902`–`:921`.
  - `_MathOverlayWidget` `:1022`–`:1360` (preview `:1131`, buttons `:1284`).
  - In-overlay LaTeX toggle button `:1256`–`:1268` (uses `LucideIcons.messageSquare`, red).

### Viewer host / toolbar
- `lib/widgets/pdf_viewer_widget_w.dart` — part owner.
  - `bool _isLatex` view state `:115`.
  - Bottom `TextFormattingToolbar` wiring incl. `onToggleLatex` `:1628`–`:1650`.
  - Right-panel `onLatexChanged` wiring `:1877`–`:1883`.
  - `TextFormattingToolbar` class `:2134`+; LaTeX button (function icon) `:2258`–`:2271`.
- `lib/widgets/pdf_viewer_widget_overlay.dart` — builds `DraggableTextWidget`s.
  - Effective `isLatex` from live temp styles else model `:29`–`:31`, passed `:56`.
  - Overlay toggle `onToggleLatex` `:110`–`:118`; on tap loads styles incl. `_isLatex` `:131`.
- `lib/widgets/pdf_viewer_widget_gestures.dart` — creation paths.
  - `_addTextAt` `:233`–`:269`, sets `isLatex: _isLatex` `:247`.
  - `_addExplanationAsTextOnPage` `:271`–`:330`, sets `isLatex: _isLatex` `:304`
    (**defect D1**).
  - `_updateCurrentEditingText` pushes current `_isLatex` `:322`–`:334`.
- `lib/widgets/viewer_components/viewer_right_panel.dart` — style panel.
  - `isLatex` / `onLatexChanged` `:41`, `:60`.
  - Effective flag `:183`–`:186`; **LaTeX switch** `:510`–`:547`.
  - Calls into `_applyTextStyleToSelection` `:1014`, `:1031`.

### State hub
- `lib/providers/app_state.dart`
  - load mapping `:2138`; soft-delete type `:3503`.
  - `startEditing` `:4212`–`:4230`; `updateEditingStyle` `:4232`–`:4258`;
    `applyTextStyleToTarget` `:4261`–`:4310`; `getEditingStyles` `:4312`;
    `endEditing` `:4320`–`:4350`.

### Models
- `lib/models/annotations.dart` — `PdfComment` (`:117`–`:245`).
- `lib/models/isar_models.dart` — `IsarComment` `:309`; `DeletedAnnotation` `:346`.
- `lib/models/isar_models.g.dart` — generated, do not hand-edit.

### Services
- `lib/services/file_manager_service.dart` — Isar mapping `:1393`–`:1485`.
- `lib/services/sync_service.dart` — upload/diff of comments `:1081`, `:885`–`:896`.

### AI chat LaTeX (read-only math from the model)
- `lib/widgets/viewer_components/viewer_right_panel.dart`
  - System prompt forces `$...$` inline and `$$...$$` block, forbids `[ ]` and
    `\( \)` `_buildSystemPrompt` `:2245`–`:2271`.
  - `formatChatResponseForLaTeX` `:2272`–`:2302` (see defect D5).
  - Applied to every AI bubble `:2589`; `MarkdownBody` with `math_block` /
    `math_inline` builders `:2645`–`:2665`.
  - `LatexInlineSyntax` `:2838`–`:2853`; `_ScrollableMath` `:2856`–`:2928`;
    `LatexElementBuilder` `:2930`+.
- `lib/services/translation_service.dart` — prompts `:11`–`:19`; the Arabic
  explanation prompt explicitly asks for **plain text, no LaTeX**
  (`:16`–`:19`), and `explainInArabic` `:38`; fallback ring `:48`–`:77`.
- `test/ai_explanation_prompt_test.dart` — asserts the explanation prompt
  contains `بدون LaTeX` and stays plain-text.

### Related math display (not the annotation feature)
- `lib/services/math_engine.dart` — `toLatex` `:656`–`:672` (naive string replace).
- `lib/widgets/viewer_components/mini_calculator_widget.dart` —
  `_getLatexExpression` `:208`+, display `Math.tex` `:756`.
- `lib/widgets/mini_apps/power/power_calculator.dart` — `Math.tex` `:353`.
- `docs/MATH_ENGINE_GUIDE.md` — engine API.

### Dependencies (`pubspec.yaml`)
- `flutter_math_fork: ^0.7.4` (`:48`) — renderer (`Math.tex`).
- `math_expressions: ^3.1.0` (`:49`) — used only by the auto-solver.
- `flutter_markdown: ^0.7.7+1` (`:66`), `markdown: ^7.3.1` (`:67`) — chat rendering.
- `texpr: ^0.1.4` (`:71`) — calculator engine (separate from the renderer).

---

## 5. Data-flow (annotation)

```
Text tool tap
  └─ _addTextAt(isLatex: _isLatex)             gestures.dart:233
       └─ AppProvider.addComment + startEditing  app_state.dart
            └─ _tempStyles[id]['isLatex']        app_state.dart:4218
                 ├─ right panel switch ─┐
                 ├─ bottom toolbar ─────┼─ updateEditingStyle(isLatex)  :4232
                 └─ overlay button ─────┘
DraggableTextWidget(isLatex: live ? temp : model)  overlay.dart:29
  ├─ editing  → TextField + _MathOverlayWidget (preview + buttons)
  └─ display  → Math.tex(content) | Text(content)
endEditing(...)
  └─ PdfComment.copyWith(isLatex: styles['isLatex'])  app_state.dart:4339
       ├─ IsarComment.isLatex                 file_manager_service.dart:1406
       ├─ JSON (toJson)                       annotations.dart:174
       └─ Firestore comment doc                sync_service.dart:1081
```

---

## 6. The three toggle entry points (duplication risk)

`isLatex` can be flipped from three independent UI surfaces, all writing the same
temp style key:

1. **Bottom `TextFormattingToolbar`** — function icon, `pdf_viewer_widget_w.dart:2258`–`:2271`, wired at `:1628`–`:1650`.
2. **Right-panel style sheet** — "وضع LaTeX" switch, `viewer_right_panel.dart:510`–`:547`.
3. **In-editor math overlay** — red message-square button, `draggable_text_widget.dart:1256`–`:1268`.

They currently agree because they all funnel to `updateEditingStyle`, but each
carries its own label/icon/tooltip and they can drift. Any update should either
centralise the control or document the three in one place.

---

## 7. Defects and risks (prioritised)

**D1 — Explanation can be saved as LaTeX while its prompt forbids LaTeX (P1).**
`TranslationService.explainInArabic` asks the model for
"نصاً عادياً ... بدون LaTeX" (`translation_service.dart:16`–`:19`, guarded by
`test/ai_explanation_prompt_test.dart`), but `_addExplanationAsTextOnPage` stores
the result with `isLatex: _isLatex`
(`pdf_viewer_widget_gestures.dart:304`). If the user left the text tool in LaTeX
mode, a plain Arabic explanation is saved with `isLatex = true` and then rendered
by `Math.tex`, producing an error/garbage note.
Fix direction: force `isLatex: false` for explanation notes, or make the
explanation prompt emit LaTeX and keep the flag consistent.

**D2 — Display render is unconstrained (P1).**
The read-only LaTeX render is `Math.tex(widget.content)` with no `FittedBox`, no
`maxHeight`, and no `onErrorFallback` (`draggable_text_widget.dart:893`–`:901`).
The overlay preview is carefully capped (`:1107`, `:1142`) but the actual note on
the page is not. `docs/AGENTS.md` states LaTeX widgets must always be constrained
with `FittedBox` or `maxHeight` to prevent layout explosion. A long/invalid
formula can overflow or throw. Add the same guard used in the preview.

**D3 — No error fallback on persisted notes (P2).**
Only the overlay preview supplies `onErrorFallback` (`:1175`). The display path
(`:897`) and `_ScrollableMath` in chat does (`:2892`) — but the annotation
display does not. Invalid LaTeX saved to a note has no graceful fallback.

**D4 — Auto-solve on trailing `=` is surprising and uses a second engine (P2).**
`_tryAutoSolveLatex` fires on every `onChanged` when text ends with `=`, parses
with `math_expressions` (`me.Parser`, `:395`), and **appends the result to the
edited text** (`:429`). Effects: typing `x=` silently mutates the note; the
parser differs from the `texpr` engine used by the calculator; failed parses are
swallowed. Decide whether this is a feature; if kept, make it explicit, isolate
it behind LaTeX mode, and converge on one math engine.

**D5 — `formatChatResponseForLaTeX` is regex-fragile (P2).**
`viewer_right_panel.dart:2272`–`:2302`:
- Blind `replaceAll(r'\(', r'$')` / `r'\)'` can corrupt literal parentheses in
  code or text.
- The step-2/3/4 multi-line regexes assume `$...$` cannot contain a newline and
  can merge block equations into prose.
- It runs before markdown; interaction with fenced code is undefined.
Needs a small parser or at least code-fence protection + tests.

**D6 — Chat LaTeX regex ordering / edge cases (P2).**
`LatexInlineSyntax` matches `\$\$...\$\$|\$...\$` (`:2839`). Nested/escaped `$`,
currency-like `$5`, and unbalanced delimiters are not handled. `Math.tex`
fallback exists (`_ScrollableMath` `:2892`) but the split/parse may drop content.

**D7 — Hardcoded cursor offsets in symbol buttons (P2).**
`draggable_text_widget.dart:1295`–`:1342` pass literal offsets that are
inconsistent with the inserted token length (e.g. `\sum_{}^{} ` length 11 but
offset 6; `\int_{}^{} ` same). Cursor lands mid-token or outside braces. Compute
the offset from the template (e.g. index of first placeholder) instead of magic
numbers.

**D8 — Overlay is screen-pinned, not page-anchored (P3).**
`_MathOverlayWidget` is inserted into the app `Overlay` at
`bottom: viewInsets.bottom + 20` (`:1091`–`:1094`), so it floats at the screen
bottom regardless of where the note sits or whether the note is scrolled away.
This is a UX choice, not necessarily a bug, but should be deliberate and tested
with split view / multiple pages.

**D9 — Mixed Arabic + LaTeX in one note (P3).**
LaTeX notes force LTR for the whole note (`:625`–`:630`, `:895`). Arabic text
inside an `isLatex` note is not shaped/handled by `flutter_math_fork`. This is a
known limitation to document, not silently fail.

**D10 — Test coverage gap (P2).**
There is no test for: `PdfComment.isLatex` JSON/Isar round-trip, the three toggle
paths, `formatChatResponseForLaTeX`, or `LatexInlineSyntax`. Only the explanation
prompt is tested. Any update must add focused tests (see §9).

**D11 — Trash/restore uses `'math'` type but restore path is unverified (P3).**
`removeComment` records `itemType: 'math'` (`app_state.dart:3503`) while the
snapshot is just `comment.toJson()`. Confirm the restore path re-reads
`isLatex` from the snapshot rather than from `itemType`.

**D12 — Two math engines + naive `toLatex` (P3).**
`math_expressions` (auto-solve) vs `texpr` (calculator) vs the renderer. Also
`MathEngine.toLatex` (`math_engine.dart:656`) is a naive string replace that
would mis-handle `sqrt(...)` (no closing brace) and `*` inside already-correct
LaTeX. If it feeds any user-facing LaTeX, it needs fixing; if unused, remove.

---

## 8. Invariants to preserve (do not break)

- **Provider only.** No BLoC/Riverpod/GetX. State lives in `AppProvider`.
- **Isar codegen command** is `dart run build_runner build --delete-conflicting-outputs`; never Node/`npx`.
- **Math is LTR**, surrounding Arabic is RTL; keep the explicit `Directionality` wrapping.
- **Constrain every `Math.tex`** with `FittedBox` and/or `maxHeight`; never let it expand the page layout.
- **File identity** for sync is the PDF SHA-256 hash, not local ids; `isLatex` must keep riding on `PdfComment.toJson()`.
- **Comments explain why**, matching the surrounding density (house style).
- Do not edit `isar_models.g.dart` by hand.

---

## 9. Recommended update plan (for Claude)

Phase 0 — reconfirm:
- Re-read the files in §4 at the current HEAD; line numbers may have moved.
- Decide product intent for D4 (auto-solve) and D8 (overlay placement) before coding.

Phase 1 — correctness (small, testable):
- [ ] D1: explanation notes must be authored in the same format as their prompt.
- [ ] D2/D3: wrap the persisted `Math.tex` in `FittedBox` + `maxHeight` and add
      `onErrorFallback` that shows the raw text (mirror the overlay preview).
- [ ] D7: derive cursor offsets from the snippet templates.

Phase 2 — renderer robustness:
- [ ] D5: make `formatChatResponseForLaTeX` code-fence-aware; add unit tests for
      `\(...\)`, `\[...\]`, `$...$`, `$$...$$`, and fenced code.
- [ ] D6: harden `LatexInlineSyntax` (escaped `$`, unbalanced delimiters) with tests.

Phase 3 — consolidation & UX:
- [ ] §6: centralise the LaTeX toggle (one control source, three call sites) or
      explicitly document the three.
- [ ] D9: document/handle mixed Arabic + LaTeX.
- [ ] D11: verify trash → restore keeps `isLatex`.
- [ ] D12: converge on one math engine or clearly separate responsibilities.

Phase 4 — tests (must accompany Phases 1–3):
- [ ] `PdfComment` JSON + Isar round-trip preserves `isLatex`.
- [ ] `endEditing` persists the toggled `isLatex`.
- [ ] `formatChatResponseForLaTeX` cases above.
- [ ] `LatexInlineSyntax` cases above.
- [ ] A widget test that a long formula does not overflow (D2).

---

## 10. Verification commands

```powershell
git status
flutter analyze --no-pub                      # 0 errors expected
flutter test test/ai_explanation_prompt_test.dart
flutter test                                  # full suite
# Only if Isar fields change:
dart run build_runner build --delete-conflicting-outputs
```

For any purely visual change (spacing, colours, overlay look), do not add a test —
ask the user to look at it (per `.clinerules/workflow.md`).

---

## 11. Open questions for the user

1. Is the auto-append solver (D4) an intended feature? It currently edits the
   note invisibly when a line ends with `=`.
2. Should the math toolbar be a screen-bottom floating bar (D8) or anchored to
   the note on the page?
3. Should AI "explain" output be LaTeX (so it can carry formulas) or strictly
   plain text (current prompt)? This decides D1's fix.
4. Are mixed Arabic + LaTeX notes required, or is LaTeX-mode notes-only-math
   acceptable?
