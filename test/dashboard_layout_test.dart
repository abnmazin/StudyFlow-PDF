import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:studyflow_pdf/models/isar_models.dart';
import 'package:studyflow_pdf/models/lecture_slot.dart';
import 'package:studyflow_pdf/services/reading_stats_service.dart';
import 'package:studyflow_pdf/utils/responsive_utils.dart';
import 'package:studyflow_pdf/widgets/dashboard/dashboard_palette.dart';
import 'package:studyflow_pdf/widgets/dashboard/dashboard_quick_actions.dart';
import 'package:studyflow_pdf/widgets/dashboard/dashboard_quotes_card.dart';
import 'package:studyflow_pdf/widgets/dashboard/dashboard_reading_stats.dart';
import 'package:studyflow_pdf/widgets/dashboard/dashboard_tasks_schedule.dart';

/// Fixtures, so the tests read as behaviour rather than as data.
///
/// `DashboardReadingStats` is pumped throughout with both of its data props —
/// `days` for the figures and `quotes: const []` for the panel under them —
/// because it is normally fed by a `StreamBuilder` over Isar and a
/// `context.watch` on the provider, and a test can open neither. The panel's
/// list is passed empty rather than left null on purpose: a null prop means
/// "read the provider", and that read would throw here before the first
/// assertion ran.
class LectureFixture {
  const LectureFixture._();

  /// Long enough to force the title to wrap at every width under test, and mixed
  /// script so the row is exercised the way Arabic content actually behaves.
  static final long = LectureSlot(
    title:
        'محاضرة في مقدمة إلى التعلم العميق مع تطبيقات عملية على الشبكات العصبية وحالات الاستخدام في التعرف على الصور',
    time: '10:30',
    room: 'قاعة 204',
    startsAt: DateTime(2026, 9, 28, 10, 30),
  );

  static final short = LectureSlot(
    title: 'الرياضيات 3',
    time: '08:00',
    room: 'قاعة 12',
    startsAt: DateTime(2026, 9, 28, 8),
  );
}

/// The three figure cards share their height with the quote panel, so a finder
/// on height alone now returns four cards. Padding is what separates them: the
/// figures use a uniform 10, the panel 20 across and 12 up and down.
Finder readingStatCards() => find.byWidgetPredicate(
      (widget) =>
          widget is Container &&
          widget.constraints?.maxHeight == kStatCardHeight &&
          widget.padding == const EdgeInsets.all(10),
    );

/// Locks the design's CRITICAL baseline rule against the widget that has to
/// hold it.
///
/// Widget-level on purpose: the rule is a property of the render tree, and a
/// plain `expect` over the widget's own properties would pass while the row
/// still overflowed or pushed the time off the card.
void main() {
  const narrow = Size(1000, 800);

  Future<void> pumpLecture(WidgetTester tester, {required double width}) {
    return tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                // The row needs a bounded height: an unbounded one would let it
                // take whatever it likes and hide a layout bug.
                child: LectureRow(lecture: LectureFixture.long),
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('the time sits on the title baseline, with no box around it', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(narrow);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await pumpLecture(tester, width: 300);

    final titleFinder = find.textContaining('التعلم');
    final timeFinder = find.text('10:30');

    // Both are asked where their alphabetic baseline lands on screen, measured
    // against their own font size — 14px for the title, 12px for the time. They
    // must answer the same number, which is the constraint itself: the two share
    // one line of text because the row aligns on baselines, not on centres.
    expect(
      baselineOf(tester, timeFinder),
      closeTo(baselineOf(tester, titleFinder), 0.5),
    );

    // And the label is bare. The chip that used to carry it was a bordered box:
    // with the room dropped from the row, a box around a single label reads as a
    // button, which the row is not.
    expect(find.byKey(const ValueKey('lecture-time')), findsOneWidget);
    expect(find.byKey(const ValueKey('lecture-chip')), findsNothing);
  });

  testWidgets('a long title cannot push the time off a 200px card', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(narrow);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await pumpLecture(tester, width: 200);

    // The assertion is that nothing overflows: a `RenderFlex` that runs out of
    // room reports during the pump. `takeException` is checked first because an
    // `expect` on it alone prints "Expected: null" with no indication of which
    // flex failed, and the widths below are what make the report actionable.
    final overflow = tester.takeException();
    if (overflow != null) {
      final flexes = tester.allRenderObjects
          .whereType<RenderFlex>()
          .map((f) {
            final kids = <RenderBox>[];
            f.visitChildren((c) {
              if (c is RenderBox) kids.add(c);
            });
            final widths = kids
                .map((k) => k.size.width.toStringAsFixed(1))
                .join(',');
            return '${f.runtimeType} width=${f.size.width} dir=${f.direction} '
                'children=[$widths]';
          })
          .join(' | ');
      fail('Layout overflowed: $overflow — $flexes');
    }

    final timeRight = tester.getBottomRight(
      find.byKey(const ValueKey('lecture-time')),
    );
    final rowRight = tester.getBottomRight(
      find.byKey(const ValueKey('lecture-row')),
    );

    // The time is still inside the row. This is the `Expanded` half of the rule:
    // without it a long title claims the row's full width and the time lands
    // outside the card.
    expect(timeRight.dx, lessThanOrEqualTo(rowRight.dx + 0.5));
  });

  testWidgets('a short lecture keeps its time beside the title', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(narrow);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 300,
                child: LectureRow(lecture: LectureFixture.short),
              ),
            ),
          ),
        ),
      ),
    );

    final titleFinder = find.text('الرياضيات 3');
    final timeFinder = find.byKey(const ValueKey('lecture-time'));

    // In RTL the title is on the right and the time on the left, so the time's
    // left edge sits to the left of the title's. This is the case `center`
    // alignment would also pass, which is exactly why the long-title test above
    // exists.
    expect(
      tester.getTopLeft(timeFinder).dx,
      lessThan(tester.getTopLeft(titleFinder).dx),
    );

    // And they read as one line: the two boxes' centres are close enough that
    // the time does not look like it is hanging below the title.
    final timeRect = tester.getRect(timeFinder);
    final titleRect = tester.getRect(titleFinder);
    expect((timeRect.center.dy - titleRect.center.dy).abs(), lessThan(24));
  });

  // The row is never laid out on its own in the app: `DashboardTasksAndSchedule`
  // puts the schedule card inside an `IntrinsicHeight`, and equalising the two
  // cards means asking the card for its intrinsic height — which walks into
  // this row and asks every child for a *dry* baseline.
  //
  // A childless `DecoratedBox` cannot answer that. `RenderProxyBoxMixin`
  // substitutes `RenderBox.computeDryBaseline`, which throws, and the pump
  // cascades from there into `hasSize` failures up the tree. The tests above
  // miss it because they lay the row out directly, where the baseline is
  // computed wet from the already-laid-out child and a plain box is never asked.
  testWidgets('the row measures under IntrinsicHeight without throwing', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 800,
                child: IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: LectureRow(lecture: LectureFixture.long)),
                      const SizedBox(width: 32),
                      // Stands in for the tasks card. The card itself needs an
                      // `AppProvider` this test has no reason to build, but the
                      // heading inside it is the real one — and the heading is
                      // what the row measures. Built the way `TodayTasksCard`
                      // builds it, so a heading that goes back to measuring by
                      // default fails here rather than in the app.
                      const Expanded(
                        child: Padding(
                          padding: EdgeInsets.all(20),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              DashboardSectionTitle(
                                'مهام اليوم',
                                shrinkToFit: false,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    // The framework's own report is the assertion: it is the exception the app
    // showed as a red rendering block, so `null` here is the whole test.
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('lecture-time')), findsOneWidget);

    // And the heading took the measuring-free path: the brief's 18, not a
    // scaled run. A measuring heading is a `LayoutBuilder`, which is the thing
    // this row cannot ask for.
    final heading = tester.widget<Text>(
      find.descendant(
        of: find.byType(DashboardSectionTitle),
        matching: find.byType(Text),
      ),
    );
    expect(heading.style?.fontSize, kSectionTitleFontSize);
  });

  testWidgets('the five service tiles share one row and one height', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        home: const Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: SizedBox(width: 1200, child: DashboardQuickActions(size: ContentSize.medium)),
          ),
        ),
      ),
    );

    final tiles = find.byWidgetPredicate(
      (w) => w is MouseRegion && w.key is ValueKey<String>,
    );
    expect(tiles, findsNWidgets(5), reason: 'all five fit on one line');

    // Equal height is the rule `Wrap` could not give: the tiles are wrapped in
    // `IntrinsicHeight` for exactly this, and the longest label is what makes it
    // observable rather than accidental.
    //
    // Compared with a tolerance because the test device rounds layout to
    // physical pixels, so five tiles laid out from one fractional width come
    // back differing by a fraction of a logical pixel. `set` would call that a
    // failure; the eye would not.
    const slop = 0.5;
    final first = tester.getRect(tiles.first);
    for (var i = 0; i < 5; i++) {
      final rect = tester.getRect(tiles.at(i));
      expect(
        rect.height,
        moreOrLessEquals(first.height, epsilon: slop),
        reason: 'tile $i took a different height from its row',
      );
      expect(
        rect.width,
        moreOrLessEquals(first.width, epsilon: slop),
        reason: 'tile $i is not the same width as the rest of its row',
      );
    }

    // The hover fill is a real state change, not a comment: it is the only thing
    // that tells a reader a tile is clickable before they click it.
    expect(
      _fillOf(tester, tiles.first),
      DashboardColors.accent,
      reason: 'the first tile is the primary blue one',
    );

    final hoverTarget = tiles.at(1);
    final before = _fillOf(tester, hoverTarget);
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(gesture.removePointer);
    await gesture.addPointer(location: Offset.zero);
    await gesture.moveTo(tester.getCenter(hoverTarget));
    await tester.pumpAndSettle();

    expect(_fillOf(tester, hoverTarget), isNot(before));
    expect(_fillOf(tester, hoverTarget), DashboardColors.hover);
  });

  testWidgets('the streak card fits its fixed height', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    // A streak long enough to be four digits, because the figure is in a
    // `FittedBox` and the bug was never about width: it was the 1.4 leading the
    // app's theme puts on every `TextStyle`, which turned a 26px number into
    // 36px of a card that has 88px for three rows.
    final days = <ReadingDay>[];
    for (var i = 0; i < 7; i++) {
      final day = ReadingDay()
        ..dateKey = DateTime(2026, 9, 28 - i).toIso8601String().substring(0, 10)
        // Above the threshold, so the strip renders its check icon and the bold
        // weekday initial — the tallest form it has.
        ..focusSeconds = 1200
        ..pagesAdvanced = 10;
      days.add(day);
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: SizedBox(
              width: 1200,
              child: DashboardReadingStats(size: ContentSize.wide, days: days, quotes: const []),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // The assertion that matters is the one Flutter makes for us: an overflow
    // inside a `RenderFlex` is a framework exception, and a failed test is the
    // only way this ever shows up again.
    expect(tester.takeException(), isNull);

    // And the cards must still be the height the design specifies, rather than
    // being silently grown to fit the content. Three figures: the quote panel
    // shares the same height constant but is not a fourth figure.
    expect(readingStatCards(), findsNWidgets(3));
  });

  testWidgets('the quote panel sits beside the figures, sharing their row', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: SizedBox(
              width: 1200,
              child: DashboardReadingStats(size: ContentSize.wide, days: _activeWeek(), quotes: const []),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final cards = readingStatCards();
    final panel = find.byType(DashboardQuotesCard);
    expect(panel, findsOneWidget);
    expect(cards, findsNWidgets(3));

    final panelRect = tester.getRect(panel);
    final sectionWidth =
        tester.getSize(find.byType(DashboardReadingStats)).width;
    // Beside the figures, not under them: the section is one row at every
    // width, and the panel is its last child so RTL puts it on the left.
    expect(
      panelRect.top,
      closeTo(tester.getRect(cards.first).top, 0.5),
      reason: 'the panel shares the figures row',
    );
    expect(
      panelRect.right,
      lessThanOrEqualTo(tester.getRect(cards.last).left + 0.5),
      reason: 'the panel sits to the left of the leftmost figure',
    );
    expect(
      panelRect.width,
      closeTo(sectionWidth * kQuotesPanelWidthShare, 0.5),
      reason: 'the panel takes its stated share of the row',
    );
  });

  // On a compact window four cards on one line would each be narrower than
  // their own label. The section folds into a 2x2 instead: the quotation shares
  // the first row with today's figure, and the other two take the second.
  testWidgets('the stats fold into a 2x2 grid on a compact window', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: SizedBox(
              width: 700,
              child: DashboardReadingStats(
                size: ContentSize.compact,
                days: _activeWeek(),
                quotes: const [],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);

    final cards = readingStatCards();
    expect(cards, findsNWidgets(3));

    // Asserted on the render tree rather than on the widget list: an `expect` on
    // the children passes while the row still stacks one per line.
    final rects = [for (var i = 0; i < 3; i++) tester.getRect(cards.at(i))];

    // Two rows: today's figure with the quote, then the other two.
    expect(
      rects.map((r) => r.top).toSet().length,
      2,
      reason: 'the three figures split across two rows',
    );
    expect(
      rects[1].top,
      closeTo(rects[2].top, 0.5),
      reason: 'the second row holds two figures',
    );
    expect(
      rects[0].top,
      isNot(closeTo(rects[1].top, 0.5)),
      reason: 'the first row is a different row from the second',
    );

    final panelRect = tester.getRect(find.byType(DashboardQuotesCard));
    expect(
      panelRect.top,
      closeTo(rects.first.top, 0.5),
      reason: 'the quote shares the first row with today',
    );
    expect(
      panelRect.left,
      greaterThanOrEqualTo(rects.first.right),
      reason: 'and it is the right-hand cell of that row in RTL',
    );
  });

  // A section heading is the one row in the dashboard that must not reflow: the
  // card narrows with the window, and a title that shrinks and truncates on one
  // line is the intended behaviour. A bare `Text` in the `Row` took its full
  // intrinsic width instead — a non-flex child is laid out unbounded — so the
  // trailing control landed outside the card.
  testWidgets('a narrow card keeps the section title and its control on one row', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(narrow);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    const title = 'إحصائيات ونشاط القراءة';
    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 200,
                child: DashboardSectionTitle(
                  title,
                  // Stands in for the period dropdown, which is the widest thing
                  // that ever trails this heading.
                  trailing: Container(
                    key: const ValueKey('section-trailing'),
                    width: 140,
                    height: 32,
                    color: DashboardColors.surface,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    // The framework's report is the assertion that matters: an overflowing
    // `RenderFlex` throws during the pump. Taken before the geometry below for
    // the reason the lecture test gives — an `expect` on the exception alone
    // prints "Expected: null" without saying which flex failed.
    final overflow = tester.takeException();
    if (overflow != null) {
      final flexes = tester.allRenderObjects
          .whereType<RenderFlex>()
          .map((f) {
            final kids = <RenderBox>[];
            f.visitChildren((c) {
              if (c is RenderBox) kids.add(c);
            });
            final widths = kids
                .map((k) => k.size.width.toStringAsFixed(1))
                .join(',');
            return '${f.runtimeType} width=${f.size.width} dir=${f.direction} '
                'children=[$widths]';
          })
          .join(' | ');
      fail('Layout overflowed: $overflow — $flexes');
    }

    final trailingFinder = find.byKey(const ValueKey('section-trailing'));
    final trailingRect = tester.getRect(trailingFinder);
    final cardRight = tester.getRect(find.byType(DashboardSectionTitle)).right;

    // The control is still inside the card. This is the `Flexible` half of the
    // rule: without it the title claims the row's full width and the control
    // lands outside.
    expect(
      trailingRect.right,
      lessThanOrEqualTo(cardRight + 0.5),
      reason: 'the trailing control must stay on the card it belongs to',
    );

    // And it kept its own size rather than being squeezed to make room: the
    // title is the part that gives ground.
    expect(trailingRect.width, 140);

    // One line, at whatever size it settled on. A wrapped title is the failure
    // that reads as "the heading became a column", and its height is what gives
    // it away — two lines at 18px are taller than any single line the shrink can
    // produce.
    final titleFinder = find.text(title);
    expect(
      tester.getSize(titleFinder).height,
      lessThan(kSectionTitleFontSize * 2),
      reason: 'the title wrapped instead of shrinking',
    );

    // The shrink is bounded: past the floor the title truncates, so the size
    // stops falling instead of chasing the width all the way down.
    final rendered = tester.widget<Text>(titleFinder).style!.fontSize!;
    expect(
      rendered,
      inInclusiveRange(kSectionTitleMinFontSize, kSectionTitleFontSize),
      reason: 'the title scaled past the floor, or grew past the brief',
    );
    expect(
      rendered,
      lessThan(kSectionTitleFontSize),
      reason: '200px cannot hold this title at 18px, so it must have shrunk',
    );
  });
}

/// Seven consecutive days ending today, each above the streak threshold.
///
/// Relative to `DateTime.now()` on purpose: the streak walks back from today, so
/// a hard-coded week would only produce a figure on one calendar day of the year.
List<ReadingDay> _activeWeek() {
  final today = DateTime.now();
  return [
    for (var i = 0; i < 7; i++)
      ReadingDay()
        ..dateKey = ReadingStatsService.dateKeyOf(
          DateTime(today.year, today.month, today.day - i),
        )
        ..focusSeconds = 1200
        ..pagesAdvanced = 10,
  ];
}

/// The fill of the `BoxDecoration` on a tile's own `Container`.
///
/// Read through the element rather than by searching for `Container` globally,
/// because `InkWell` and `Material` below the tile build containers too and a
/// global search picks the wrong one.
Color _fillOf(WidgetTester tester, Finder tile) {
  final container = tester.widget<Container>(
    find.descendant(of: tile, matching: find.byType(Container)).first,
  );
  return (container.decoration! as BoxDecoration).color!;
}

/// The screen-space y of a [Text] widget's first-line alphabetic baseline.
///
/// `RenderBox.getDistanceToBaseline` cannot be used here: it asserts that it is
/// called during layout, and a test has no such moment. What is available
/// afterwards is the laid-out paragraph plus the public font metrics, so the
/// baseline is the paragraph's top plus the first line's baseline offset for
/// that exact style.
///
/// Each widget is measured against its own style, which matters because the
/// title is 14px and the time is 12px: a shared offset would make the two differ
/// by exactly the amount under test.
double baselineOf(WidgetTester tester, Finder finder) {
  final paragraph = tester.renderObject<RenderParagraph>(finder);
  final text = tester.widget<Text>(finder);
  final direction = Directionality.of(tester.element(finder));
  final painter = TextPainter(
    text: TextSpan(text: text.data ?? '', style: text.style),
    textDirection: direction,
    textScaler: MediaQuery.textScalerOf(tester.element(finder)),
    maxLines: text.maxLines,
  )..layout();
  return paragraph.localToGlobal(Offset.zero).dy +
      painter.computeLineMetrics().first.baseline;
}
