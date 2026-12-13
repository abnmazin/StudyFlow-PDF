import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:studyflow_pdf/models/isar_models.dart';
import 'package:studyflow_pdf/services/reading_stats_service.dart';
import 'package:studyflow_pdf/utils/responsive_utils.dart';
import 'package:studyflow_pdf/widgets/dashboard/dashboard_page.dart';
import 'package:studyflow_pdf/widgets/dashboard/dashboard_palette.dart';
import 'package:studyflow_pdf/widgets/dashboard/dashboard_quick_actions.dart';
import 'package:studyflow_pdf/widgets/dashboard/dashboard_reading_stats.dart';
import 'package:studyflow_pdf/widgets/dashboard/dashboard_quotes_card.dart';

/// The home page's responsive contract, at the five widths the brief names.
///
/// The page itself cannot be pumped here: its top bar, task list and schedule
/// read `AppProvider`, and constructing that opens Firebase and Isar. This file
/// therefore reproduces the page's *frame* — the same `dashboardFrameFor`
/// tiers and centring inset — around the two sections that carried the reported
/// bugs (the service row and the reading grid), plus a height-matched stand-in
/// for the task/schedule pair and the tutorial banner. That keeps the test
/// runnable with no services while still failing on a real overflow or a lost
/// service tile.
void main() {
  // 700 is not in the brief's list; it is here because the named widths all
  // land in the medium or wide tier once the sidebar is subtracted, and the
  // compact grid would otherwise never be exercised.
  const widths = <double>[700, 900, 1200, 1583, 1917, 2560];

  /// The width the painter leaves a page after the shell's sidebar.
  ///
  /// Mirrors `main.dart`: the home page hands the sidebar to a drawer below
  /// [ContentBreakpoints.shellCompactWidth], so the content takes the whole
  /// window there.
  double contentWidthFor(double windowWidth) =>
      windowWidth >= ContentBreakpoints.shellCompactWidth ? windowWidth - 320 : windowWidth;

  Finder serviceTiles() =>
      find.byWidgetPredicate((w) => w is MouseRegion && w.key is ValueKey<String>);

  Finder statCards() => find.byWidgetPredicate(
    (w) =>
        w is Container &&
        w.constraints?.maxHeight == kStatCardHeight &&
        w.padding == const EdgeInsets.all(10),
  );

  Future<void> pumpHome(WidgetTester tester, double windowWidth) async {
    final contentWidth = contentWidthFor(windowWidth);
    final frame = dashboardFrameFor(contentWidth);
    final sidebarWidth = windowWidth - contentWidth;

    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: Row(
              children: [
                if (sidebarWidth > 0)
                  SizedBox(
                    width: sidebarWidth,
                    child: const ColoredBox(color: DashboardColors.background),
                  ),
                Expanded(
                  child: ColoredBox(
                    color: DashboardColors.background,
                    child: SingleChildScrollView(
                      padding: EdgeInsets.symmetric(
                        horizontal: frame.sidePad,
                        vertical: kDashboardPagePadding,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          DashboardQuickActions(size: frame.size),
                          const SizedBox(height: kDashboardSectionGap),
                          // The real pair needs a provider; this keeps the
                          // page's vertical rhythm and its stacking height so
                          // the scroll view is exercised the same way.
                          SizedBox(
                            height: frame.size == ContentSize.compact
                                ? kDashboardPairHeight * 2 + 32
                                : kDashboardPairHeight,
                          ),
                          const SizedBox(height: kDashboardSectionGap),
                          DashboardReadingStats(
                            size: frame.size,
                            days: _activeWeek(),
                            quotes: const [],
                          ),
                          const SizedBox(height: kDashboardSectionGap),
                          Container(
                            constraints: const BoxConstraints(minHeight: 104),
                            decoration: DashboardColors.card(radius: 16),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    // One frame lays the page out; the second settles the reading stream
    // (`Stream.value`) so the stat cards exist when the assertions run. No
    // `pumpAndSettle`: the quote panel arms a 12-second timer and settling a
    // page with a live timer would burn the test's clock.
    await tester.pump();
    await tester.pump();
  }

  for (final width in widths) {
    testWidgets('the home frame is intact at $width px wide', (tester) async {
      await tester.binding.setSurfaceSize(Size(width, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await pumpHome(tester, width);

      // An overflow inside a `RenderFlex` is a framework exception; `null` here
      // is the whole test.
      expect(tester.takeException(), isNull);

      // Five services, always: the old fixed-width rows left an empty slot
      // when they wrapped.
      expect(serviceTiles(), findsNWidgets(5));
      for (final label in const [
        'رفع PDF',
        'دمج ملفات',
        'صور إلى PDF',
        'مجلد جديد',
        'ترجمة الملفات',
      ]) {
        expect(
          find.byKey(ValueKey('service-tile-$label')),
          findsOneWidget,
          reason: '$label is missing at $width px',
        );
      }

      final contentWidth = contentWidthFor(width);
      final size = ContentBreakpoints.of(contentWidth);
      final rects = [
        for (var i = 0; i < 5; i++) tester.getRect(serviceTiles().at(i)),
      ];

      if (size == ContentSize.compact) {
        // 2 + 2 + 1, with the odd last tile taking the full row rather than
        // sitting beside a hole.
        expect(
          rects.map((r) => r.top).toSet().length,
          3,
          reason: 'the fifth tile needs its own row',
        );
        expect(
          rects.last.width,
          greaterThan(rects.first.width),
          reason: 'the odd last tile stretches across the row',
        );
      } else {
        expect(
          rects.map((r) => r.top).toSet().length,
          1,
          reason: 'wide and medium keep the five in one row',
        );
      }

      // The column is centred and clamped rather than stretched.
      expect(
        tester.getSize(find.byType(DashboardQuickActions)).width,
        lessThanOrEqualTo(kDashboardContentMaxWidth + 0.5),
      );

      // The reading grid: one row on wide/medium, 2x2 on compact.
      expect(statCards(), findsNWidgets(3));
      final cardTops = [
        for (var i = 0; i < 3; i++) tester.getRect(statCards().at(i)).top,
      ];
      final panelTop = tester.getRect(find.byType(DashboardQuotesCard)).top;
      expect(
        cardTops.toSet().length,
        size == ContentSize.compact ? 2 : 1,
        reason: 'the reading cards take the grid the tier asks for',
      );
      expect(
        panelTop,
        closeTo(cardTops.first, 0.5),
        reason: 'the quote shares the first reading row',
      );
    });
  }
}

/// Seven consecutive days ending today, so the figures have something to draw.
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
